import Darwin
import Foundation

/// Non-resumable sources write inside a private sibling directory. Only a
/// complete regular file may be published, and a competing writer always wins.
final class SourceDownload: Sendable {
    let directory: URL
    let file: URL
    private let parentFD: Int32
    private let directoryFD: Int32

    static func checkRange(offset: Int, length: Int) throws {
        guard offset >= 0, length > 0, length <= Int(UInt32.max), offset <= Int.max - length else {
            throw ImportError.invalid("The requested photo byte range is invalid.")
        }
    }

    static func requireUnused(_ destination: URL) throws {
        var info = stat()
        let name = destination.lastPathComponent
        guard destination.isFileURL, !destination.hasDirectoryPath, !destination.path.utf8.contains(0),
              !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
              lstat(destination.path, &info) != 0, errno == ENOENT else {
            throw ImportError.invalid("Choose a new file for the download.")
        }
    }

    init(destination: URL) throws {
        try Task.checkCancellation()
        try Self.requireUnused(destination)
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let dir = ".fujikit-\(UUID().uuidString)"
        directory = parent.appendingPathComponent(dir, isDirectory: true)
        file = directory.appendingPathComponent(destination.lastPathComponent, isDirectory: false)
        let parentHandle = open(parent.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parentHandle >= 0, mkdirat(parentHandle, dir, 0o700) == 0 else {
            if parentHandle >= 0 { close(parentHandle) }
            throw ImportError.invalid("Cannot create a private download folder.")
        }
        let handle = openat(parentHandle, dir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard handle >= 0 else {
            unlinkat(parentHandle, dir, AT_REMOVEDIR)
            close(parentHandle)
            throw ImportError.invalid("Cannot open the private download folder.")
        }
        parentFD = parentHandle
        directoryFD = handle
    }

    deinit {
        // Never recursively remove a directory, even if a provider misbehaves.
        unlinkat(directoryFD, file.lastPathComponent, 0)
        close(directoryFD)
        unlinkat(parentFD, directory.lastPathComponent, AT_REMOVEDIR)
        close(parentFD)
    }

    func publish(savedAs name: String? = nil, expectedSize: Int? = nil) throws -> Int {
        try Task.checkCancellation()
        let target = file.lastPathComponent
        let saved = name ?? target
        var info = stat()
        guard !saved.isEmpty, saved != ".", saved != "..", !saved.contains("/"),
              !saved.contains("\\"), !saved.utf8.contains(0),
              fstatat(directoryFD, saved, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size > 0 else {
            throw ImportError.incomplete("The provider did not return a regular photo file.")
        }
        defer { if saved != target { unlinkat(directoryFD, saved, 0) } }
        if let expectedSize, info.st_size != expectedSize {
            throw ImportError.incomplete("The photo's size changed. Refresh the listing and try again.")
        }
        guard renameatx_np(directoryFD, saved, parentFD, target, UInt32(RENAME_EXCL)) == 0 else {
            throw ImportError.invalid("Cannot publish the photo. Choose a new destination.")
        }
        return Int(info.st_size)
    }
}
