import Darwin
import Foundation

/// Foundation can normalize /private/var back to the /var symlink. Owned test
/// fixtures need the actual physical root to exercise strict no-follow readers.
nonisolated func physicalTestTemporaryDirectory() throws -> URL {
    guard let path = realpath(FileManager.default.temporaryDirectory.path, nil) else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { free(path) }
    return URL(fileURLWithPath: String(cString: path), isDirectory: true)
}
