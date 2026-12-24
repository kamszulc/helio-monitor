import Foundation
import HelioProtocol
import Testing

@testable import helio_probe

/// With files of its own; the real key file is never touched.
@Suite struct KeyFileTests {
    private let folder: URL
    private let file: URL
    private let digits = (0..<16).map { String(format: "%02x", $0 + 0x30) }.joined()

    init() throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        file = folder.appending(path: "key")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func write(_ text: String, permissions: Int = 0o600) {
        FileManager.default.createFile(
            atPath: file.path(percentEncoded: false), contents: Data(text.utf8),
            attributes: [.posixPermissions: permissions])
    }

    @Test(arguments: ["", "\n"]) func readsTheKey(ending: String) throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        write(digits + ending)
        #expect(try KeyFile.load(from: file) == AuthKey(hex: digits))
    }

    @Test(arguments: [0o640, 0o604, 0o644, 0o660, 0o610]) func refusesAFileOthersCanOpen(permissions: Int) {
        defer { try? FileManager.default.removeItem(at: folder) }
        write(digits, permissions: permissions)
        #expect(throws: KeyFile.Problem.readableByOthers) { try KeyFile.load(from: file) }
    }

    @Test func refusesWhatIsNotAKeyFile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(throws: KeyFile.Problem.missing) { try KeyFile.load(from: file) }
        #expect(throws: KeyFile.Problem.notAFile) { try KeyFile.load(from: folder) }
        write(digits)
        let link = folder.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: KeyFile.Problem.notAFile) { try KeyFile.load(from: link) }
    }

    @Test func errorsDoNotRepeatTheContent() {
        defer { try? FileManager.default.removeItem(at: folder) }
        for text in ["", digits.dropLast(2) + "zz", digits + "00", "secret"] {
            write(String(text))
            #expect {
                try KeyFile.load(from: file)
            } throws: { error in
                error as? KeyFile.Problem == .notAKey && !"\(error)".contains("secret") && !"\(error)".contains("3031")
            }
        }
    }
}
