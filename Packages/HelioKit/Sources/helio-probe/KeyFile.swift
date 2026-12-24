import Darwin
import Foundation
import HelioProtocol

/// The auth key on this Mac. Errors never repeat what the file contains.
enum KeyFile {
    static var standard: URL { .homeDirectory.appending(path: ".config/helio-monitor/auth_key") }

    enum Problem: Error, Equatable, CustomStringConvertible {
        case missing
        case notAFile
        case notYours
        case readableByOthers
        case unreadable
        case notAKey

        var description: String {
            switch self {
            case .missing: "There is no key file, ~/.config/helio-monitor/auth_key"
            case .notAFile: "The key file is not a regular file"
            case .notYours: "The key file belongs to another user"
            case .readableByOthers: "Other users can open the key file. Run: chmod 600 ~/.config/helio-monitor/auth_key"
            case .unreadable: "The key file cannot be read"
            case .notAKey: "The key file does not contain 32 hex digits"
            }
        }
    }

    static func load(from url: URL = standard) throws(Problem) -> AuthKey {
        // Opened first and checked after that, so the file cannot be swapped in between.
        let file = open(url.path(percentEncoded: false), O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard file >= 0 else {
            switch errno {
            case ENOENT: throw .missing
            case ELOOP: throw .notAFile
            default: throw .unreadable
            }
        }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0 else { throw .unreadable }
        guard info.st_mode & S_IFMT == S_IFREG else { throw .notAFile }
        guard info.st_uid == getuid() else { throw .notYours }
        guard info.st_mode & 0o077 == 0 else { throw .readableByOthers }

        var bytes = [UInt8](repeating: 0, count: 256)
        let count = read(file, &bytes, bytes.count)
        guard count >= 0 else { throw .unreadable }
        guard let text = String(bytes: bytes.prefix(count), encoding: .utf8), let key = try? AuthKey(hex: text) else {
            throw .notAKey
        }
        return key
    }
}
