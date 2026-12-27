// A folder on disk as a source: the SD card in a reader (/Volumes/…/DCIM), or files Image Capture.app / AirDrop already
// copied somewhere. Same library, manifest and dedupe as the camera routes. Platform-neutral.
import Darwin
import Foundation

public final class FolderSource: PhotoSource, @unchecked Sendable {
    public let route = ImportRoute.folder
    public let root: URL
    private let lock = NSLock()
    private var paths: [String: URL] = [:]

    public init(root: URL) { self.root = root }

    public func list(hint: ListHint) async throws -> [ImportItem] {
        var out: [ImportItem] = []
        var folders = [root]
        while let folder = folders.popLast() {
            let directory = try ImportDirectory.pin(folder)
            for name in try directory.visibleNames() {
                try Task.checkCancellation()
                guard let info = try directory.info(name) else { continue }
                let url = folder.appendingPathComponent(name, isDirectory: info.st_mode & S_IFMT == S_IFDIR)
                if info.st_mode & S_IFMT == S_IFDIR {
                    folders.append(url)
                    continue
                }
                guard info.st_mode & S_IFMT == S_IFREG, ImportFileKind(filename: name) != .other else { continue }
                let id = "file:" + url.path
                lock.withLock { paths[id] = url }
                let exif = ExifReader.read(url: url)
                // Camera file times are the local capture clock for HEIF/MOV.
                let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
                out.append(ImportItem(id: id, name: name, size: Int(info.st_size),
                                      captured: exif?.captured ?? CaptureTime(date: modified), camera: exif?.model))
            }
        }
        return out
    }

    public func thumbnail(for item: ImportItem) async throws -> Data? {
        guard let url = url(item), let h = try? ImportDirectory.readFile(at: url) else { return nil }
        defer { try? h.close() }
        return (try? h.read(upToCount: 65_536)).flatMap(ExifReader.read)?.thumbnail
    }

    public func read(_ item: ImportItem, offset: Int, length: Int) async throws -> Data? {
        try SourceDownload.checkRange(offset: offset, length: length)
        guard let url = url(item), let h = try? ImportDirectory.readFile(at: url) else { return nil }
        defer { try? h.close() }
        try h.seek(toOffset: UInt64(offset))
        return try h.read(upToCount: length)
    }

    public func download(_ item: ImportItem, to destination: URL, progress: @escaping @Sendable (Int, Int?) -> Void) async throws -> Int {
        guard let url = url(item) else { throw ImportError.invalid("\(item.name) isn't in this listing") }
        let input = try ImportDirectory.readFile(at: url)
        defer { try? input.close() }
        let staged = try SourceDownload(destination: destination)
        let output = try staged.createFile()
        let fd = output.fileDescriptor
        guard fcopyfile(input.fileDescriptor, fd, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
            throw ImportError.incomplete("Unable to copy the source photo.")
        }
        try output.close()
        let size = try staged.publish(expectedSize: item.size)
        progress(size, item.size)
        return size
    }

    public func close() async {}

    private func url(_ item: ImportItem) -> URL? { lock.withLock { paths[item.id] } }
}
