// Where imported photos land and how we remember them.
//
//   ~/Pictures/Dial In/2026-10-09/DSCF1802.JPG     original name, original bytes (EXIF untouched)
//   ~/Pictures/Dial In/2026-10-09/manifest.json    file, capture time, size, route, for every import
//   ~/Pictures/Dial In/2026-10-09/.thumbs/…        the camera's 160×120 previews (hidden: not photos)
//   ~/Pictures/Dial In/.incoming/…                 downloads in progress (resumable .part files)
//
// On iOS the root is the app's Documents/Dial In. Platform-neutral.
import CryptoKit
import Darwin
import Foundation

// A name from a camera, a provider or a saved manifest is exactly one component.
// Keep user-selected roots (including mounted libraries) separate from these names.
enum ImportPath {
    static func check(_ name: String) throws {
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
              !name.utf8.contains(0), name.lowercased() != "manifest.json" else {
            throw ImportError.invalid("Expected a single photo name or day folder.")
        }
    }

    static func checkNode(_ url: URL, directory: Bool = false) throws {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return }
            throw ImportError.invalid("Cannot inspect \(url.lastPathComponent).")
        }
        guard info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG) else {
            throw ImportError.invalid("Unexpected file type for \(url.lastPathComponent).")
        }
    }
}

/// One day folder's record of what was imported. Written as `manifest.json` next to the photos.
public struct ImportManifest: Codable, Sendable, Equatable {
    public var version: Int
    public var day: String
    public var files: [Entry]

    public struct Entry: Codable, Sendable, Equatable {
        /// Name in the folder (the camera's name, unless a different file already had it).
        public var file: String
        /// The camera's file name.
        public var originalName: String
        /// Capture time, "2026-10-09T14:30:12" (+offset when known).
        public var captured: String?
        /// Bytes.
        public var size: Int
        /// usb | wifi | photos | folder
        public var route: String
        /// When we copied it (UTC, ISO 8601).
        public var importedAt: String
        /// "X100VI" when known.
        public var camera: String?
        /// The size the camera announced, when the file that arrived is smaller (a resized copy).
        public var listedSize: Int?

        public init(file: String, originalName: String, captured: String?, size: Int, route: String, importedAt: String, camera: String?,
                    listedSize: Int? = nil) {
            self.file = file
            self.originalName = originalName
            self.captured = captured
            self.size = size
            self.route = route
            self.importedAt = importedAt
            self.camera = camera
            self.listedSize = listedSize
        }
    }

    public init(day: String, files: [Entry] = []) {
        version = 1
        self.day = day
        self.files = files
    }

    /// Already imported: same camera file name and the same size. When the source can't tell the size before
    /// downloading (Photos library), the same capture second counts instead. So an original from the camera is never
    /// blocked by a smaller phone-transfer copy, but a Photos-library copy of a photo already imported from the camera is skipped.
    public func entry(matching item: ImportItem) -> Entry? {
        files.first { e in
            guard e.originalName.caseInsensitiveCompare(item.name) == .orderedSame else { return false }
            if let size = item.size { return size == e.size || size == e.listedSize }
            guard let t = item.captured else { return true }
            return e.captured.flatMap(CaptureTime.parseISO) == t
        }
    }
}

public actor ImportLibrary {
    public nonisolated let root: URL
    private let fm = FileManager.default

    /// `~/Pictures/Dial In` on the Mac; `Documents/Dial In` in an iOS app.
    public static var defaultRoot: URL {
        #if os(macOS)
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures/Dial In", isDirectory: true)
        #else
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Dial In", isDirectory: true)
        #endif
    }

    public init(root: URL = ImportLibrary.defaultRoot) {
        self.root = root
    }

    public nonisolated func folder(for day: String) -> URL { root.appendingPathComponent(day, isDirectory: true) }
    public nonisolated func manifestURL(for day: String) -> URL { folder(for: day).appendingPathComponent("manifest.json") }
    public nonisolated var incoming: URL { root.appendingPathComponent(".incoming", isDirectory: true) }

    public func manifest(for day: String) throws -> ImportManifest {
        try ImportPath.check(day)
        try ImportPath.checkNode(folder(for: day), directory: true)
        let url = manifestURL(for: day)
        try ImportPath.checkNode(url)
        guard fm.fileExists(atPath: url.path) else { return ImportManifest(day: day) }
        do {
            let manifest = try JSONDecoder().decode(ImportManifest.self, from: Data(contentsOf: url))
            guard manifest.version == 1, manifest.day == day else {
                throw ImportError.invalid("Manifest version or day does not match this folder.")
            }
            for entry in manifest.files { try ImportPath.check(entry.file) }
            return manifest
        } catch {
            throw ImportError.invalid("\(url.path) is not a readable manifest (\(error)). Move it aside and run again.")
        }
    }

    public enum Status: Sendable, Equatable {
        /// Not here yet. Save it under this name.
        case new(fileName: String)
        /// The manifest already has it.
        case already(ImportManifest.Entry)
        /// Same name and size on disk but missing from the manifest (an interrupted run): recorded, not fetched.
        case adopted(ImportManifest.Entry)
    }

    /// Decide what to do with `item` in `day`'s folder. Adopting writes the manifest.
    public func status(of item: ImportItem, day: String, route: ImportRoute) throws -> Status {
        try status(of: item, day: day, route: route, recordAdoption: true)
    }

    func status(of item: ImportItem, day: String, route: ImportRoute, recordAdoption: Bool) throws -> Status {
        try ImportPath.check(item.name)
        var m = try manifest(for: day)
        if let e = m.entry(matching: item) { return .already(e) }
        let dir = folder(for: day)
        let target = dir.appendingPathComponent(item.name)
        try ImportPath.checkNode(target)
        if let size = fileSize(target) {
            if let want = item.size, want == size, size > 0,
               item.kind != .jpeg || JPEGCheck.isComplete(target),
               !m.files.contains(where: { $0.file.caseInsensitiveCompare(item.name) == .orderedSame }) {
                let e = entry(file: item.name, item: item, size: size, route: route, captured: item.captured)
                if recordAdoption {
                    m.files.append(e)
                    try write(m)
                }
                return .adopted(e)
            }
            return .new(fileName: freeName(for: item.name, in: dir, manifest: m))
        }
        if m.files.contains(where: { $0.file.caseInsensitiveCompare(item.name) == .orderedSame }) {
            return .new(fileName: freeName(for: item.name, in: dir, manifest: m))
        }
        return .new(fileName: item.name)
    }

    /// Hidden staging path for a download in progress (resumable; same item → same path).
    public func stagingURL(for item: ImportItem) throws -> URL {
        try ImportPath.check(item.name)
        try ImportPath.checkNode(incoming, directory: true)
        try fm.createDirectory(at: incoming, withIntermediateDirectories: true)
        // Folder IDs contain whole paths. Do not splice them into a filename or collapse
        // distinct IDs such as file:a/b and file:a_b onto the same partial transfer.
        let key = try JSONEncoder().encode([item.id, item.size.map(String.init) ?? "", item.name])
        let digest = Data(SHA256.hash(data: key)).hexString
        let ext = (item.name as NSString).pathExtension
        let url = incoming.appendingPathComponent(digest).appendingPathExtension(ext)
        try ImportPath.checkNode(url)
        // A completed transfer left by a cancelled commit may be the only copy.
        // Keep it and fetch to a fresh path. Only .part files are resumable.
        if fm.fileExists(atPath: url.path) {
            return incoming.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        }
        try ImportPath.checkNode(url.appendingPathExtension("part"))
        return url
    }

    /// The camera's preview, as `<day>/.thumbs/<name>.jpg`.
    public func saveThumbnail(_ data: Data, for item: ImportItem, day: String) throws -> URL {
        try ImportPath.check(item.name)
        try ImportPath.check(day)
        try ImportPath.checkNode(folder(for: day), directory: true)
        let dir = folder(for: day).appendingPathComponent(".thumbs", isDirectory: true)
        try ImportPath.checkNode(dir, directory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(item.name + ".jpg")
        try data.write(to: url, options: .atomic)
        return url
    }

    /// Move a finished download into `day` under `fileName`, then record it. Returns the final URL and entry.
    public func commit(staged: URL, item: ImportItem, fileName: String, day: String, captured: CaptureTime?,
                       route: ImportRoute, camera: String?) throws -> (URL, ImportManifest.Entry) {
        try ImportPath.check(item.name)
        try ImportPath.check(fileName)
        try ImportPath.checkNode(staged)
        var m = try manifest(for: day)
        let dir = folder(for: day)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var name = fileName
        var dest = dir.appendingPathComponent(name)
        if fm.fileExists(atPath: dest.path) {
            name = freeName(for: item.name, in: dir, manifest: m)
            dest = dir.appendingPathComponent(name)
        }
        try fm.moveItem(at: staged, to: dest)
        let size = fileSize(dest) ?? 0
        var stamped = item
        stamped.camera = camera ?? item.camera
        var e = entry(file: name, item: stamped, size: size, route: route, captured: captured)
        if let listed = item.size, listed != size { e.listedSize = listed }
        m.files.removeAll { $0.file == name }
        m.files.append(e)
        try write(m)
        return (dest, e)
    }

    /// Remove a single entry from `day`'s manifest (e.g. after deleting an imported file so it can be re-imported).
    /// Returns true if a matching entry was removed.
    @discardableResult
    public func removeEntry(file: String, day: String) throws -> Bool {
        var m = try manifest(for: day)
        let before = m.files.count
        m.files.removeAll { $0.file.caseInsensitiveCompare(file) == .orderedSame }
        guard m.files.count != before else { return false }
        try write(m)
        return true
    }

    /// Prune entries from `day`'s manifest whose files are no longer on disk. Returns the number of entries removed.
    @discardableResult
    public func reconcile(day: String) throws -> Int {
        var m = try manifest(for: day)
        let dir = folder(for: day)
        let before = m.files.count
        m.files.removeAll { !fm.fileExists(atPath: dir.appendingPathComponent($0.file).path) }
        let removed = before - m.files.count
        if removed > 0 { try write(m) }
        return removed
    }

    /// Reconcile every day folder under `root` that has a `manifest.json`. Returns total entries removed.
    @discardableResult
    public func reconcileAll() throws -> Int {
        guard fm.fileExists(atPath: root.path) else { return 0 }
        let entries = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
        var total = 0
        for dir in entries {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            total += try reconcile(day: dir.lastPathComponent)
        }
        return total
    }

    // MARK: Helpers

    private func entry(file: String, item: ImportItem, size: Int, route: ImportRoute, captured: CaptureTime?) -> ImportManifest.Entry {
        ImportManifest.Entry(file: file, originalName: item.name, captured: (captured ?? item.captured)?.iso, size: size,
                             route: route.rawValue, importedAt: Self.stamp(), camera: item.camera)
    }

    private func write(_ m: ImportManifest) throws {
        var m = m
        try ImportPath.check(m.day)
        try ImportPath.checkNode(folder(for: m.day), directory: true)
        m.files.sort { ($0.captured ?? "", $0.file) < ($1.captured ?? "", $1.file) }
        try fm.createDirectory(at: folder(for: m.day), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(m).write(to: manifestURL(for: m.day), options: .atomic)
    }

    /// "DSCF1802_2.JPG", "_3"… the first name neither on disk nor in the manifest.
    private func freeName(for name: String, in dir: URL, manifest m: ImportManifest) -> String {
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)_\(n)" : "\(stem)_\(n).\(ext)"
            let taken = fm.fileExists(atPath: dir.appendingPathComponent(candidate).path)
                || m.files.contains { $0.file.caseInsensitiveCompare(candidate) == .orderedSame }
            if !taken { return candidate }
            n += 1
        }
    }

    private nonisolated func fileSize(_ url: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue
    }

    static func stamp(_ date: Date = Date()) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }
}

/// A download streamed to `<destination>.part` and renamed when complete. A run that dies keeps what it got and
/// the next run resumes on a 512-byte boundary. Ported from fuji-bridge FujiBridge/PartFile.swift (MIT, Copyright (c)
/// 2026 Thomas Marchand): "the body is ~40× slower from an unaligned offset" (measured on an X100VI over USB,
/// fuji-bridge docs/DEVELOPMENT.md "Measured on the body").
final class PartialFile {
    let destination: URL
    let partURL: URL
    private let handle: FileHandle
    private(set) var length: Int
    let resumedAt: Int

    init(destination: URL, expected total: Int?) throws {
        self.destination = destination
        partURL = destination.appendingPathExtension("part")
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ImportPath.checkNode(destination)
        guard !fm.fileExists(atPath: destination.path), total.map({ $0 >= 0 }) ?? true else {
            throw ImportError.invalid("Expected a new download path and a nonnegative size.")
        }
        let fd = open(partURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw ImportError.invalid("Could not open partial transfer.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw ImportError.invalid("Partial transfer is busy or not a standalone file.")
        }
        handle = file
        let size = Int(try handle.seekToEnd())
        let keep = (total.map { size <= $0 } ?? true) ? size / 512 * 512 : 0
        try handle.truncate(atOffset: UInt64(keep))
        try handle.seek(toOffset: UInt64(keep))
        length = keep
        resumedAt = keep
    }

    func append(_ data: Data) throws {
        guard !data.isEmpty else { return }
        try handle.write(contentsOf: data)
        length += data.count
    }

    func truncate(to offset: Int) throws {
        guard (0...length).contains(offset) else { throw ImportError.invalid("Invalid partial transfer offset.") }
        try handle.truncate(atOffset: UInt64(offset))
        try handle.seek(toOffset: UInt64(offset))
        length = offset
    }

    private var ownsPartial: Bool {
        var current = stat(), opened = stat()
        return fstat(handle.fileDescriptor, &opened) == 0 && lstat(partURL.path, &current) == 0
            && current.st_dev == opened.st_dev && current.st_ino == opened.st_ino && current.st_nlink == 1
    }

    func discard() {
        if ownsPartial { _ = unlink(partURL.path) }
        close()
    }

    func finish() throws {
        try handle.synchronize()
        guard ownsPartial else { throw ImportError.invalid("The partial transfer changed during download.") }
        // Hold the advisory lock through publication and refuse to replace an existing destination.
        guard renamex_np(partURL.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw ImportError.invalid("Could not finalize transfer. Check the destination and retry.")
        }
        try handle.close()
    }

    func close() { try? handle.close() }
}

/// Whole-JPEG check: starts FF D8, ends FF D9 (fuji-bridge keeps no JPEG that fails it; "a broken copy … looks like a
/// photo and is not one", fuji-bridge docs/DEVELOPMENT.md).
public enum JPEGCheck {
    public static func isComplete(_ url: URL) -> Bool {
        guard (try? ImportPath.checkNode(url)) != nil, let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        guard let head = try? h.read(upToCount: 2), head == Data([0xFF, 0xD8]),
              let end = try? h.seekToEnd(), end >= 4 else { return false }
        try? h.seek(toOffset: end - 2)
        return (try? h.read(upToCount: 2)) == Data([0xFF, 0xD9])
    }
}

/// A full-size JPEG must be complete and at least as large as the camera's advertised original.
/// Browse transfers deliberately accept smaller JPEGs; original downloads must not do that.
public enum OriginalJPEG {
    public static func isValid(_ url: URL, expectedSize: Int?) -> Bool {
        guard JPEGCheck.isComplete(url),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? Int, size >= (expectedSize ?? 4) else { return false }
        return true
    }

    /// Download to a private staging file, validate, then publish atomically. An interrupted copy never becomes
    /// an original. Existing valid originals are reused; an invalid old copy is retained under a quarantine name.
    public static func download(_ item: ImportItem, from camera: FujiWifiCamera, to destination: URL) async throws {
        try ImportPath.checkNode(destination)
        if isValid(destination, expectedSize: item.size) { return }
        var original = stat()
        let replacing = lstat(destination.path, &original) == 0
        let fm = FileManager.default
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".original-\(UUID().uuidString).jpg")
        defer {
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: staging.appendingPathExtension("part"))
        }
        await camera.setPhotoSize(.original)
        do {
            _ = try await camera.download(item, to: staging, progress: { _, _ in })
            try Task.checkCancellation()
            guard isValid(staging, expectedSize: item.size) else {
                throw ImportError.invalid("The full-size photo did not arrive completely. Try downloading it again.")
            }
            try ImportPath.checkNode(destination)
            if fm.fileExists(atPath: destination.path) {
                var current = stat()
                guard replacing, lstat(destination.path, &current) == 0,
                      original.st_dev == current.st_dev, original.st_ino == current.st_ino,
                      !isValid(destination, expectedSize: item.size) else {
                    throw ImportError.invalid("The destination changed while downloading. Check the original before retrying.")
                }
                try fm.moveItem(at: destination, to: destination.appendingPathExtension("incomplete-\(UUID().uuidString)"))
            }
            try fm.moveItem(at: staging, to: destination)
            await camera.setPhotoSize(.resized)
        } catch {
            await camera.setPhotoSize(.resized)
            throw error
        }
    }
}
