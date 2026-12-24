import Foundation
import HelioLanguage
import HelioTestSupport
import Testing

@testable import HelioBLE

struct ConnectionLogTests {
    @Test func keepsTheNewestEntries() {
        let log = ConnectionLog(limit: 2, now: { Date(timeIntervalSince1970: 5) })
        for text in ["a", "b", "c"] { log.append(text) }
        #expect(log.entries.map(\.text) == ["b", "c"])
        #expect(log.entries.first?.date == Date(timeIntervalSince1970: 5))
        log.clear()
        #expect(log.entries.isEmpty)
    }

    @Test func masksAnythingThatLooksLikeAKey() {
        let log = ConnectionLog()
        log.append("key 0x" + String(repeating: "aB", count: 16) + ", services: 0x0000 0x004b*")
        #expect(log.entries.map(\.text) == ["key 0x[hidden], services: 0x0000 0x004b*"])
    }

    @Test func survivesARestart() throws {
        let folder = URL.temporaryDirectory.appending(path: "ConnectionLogTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "connection.jsonl")
        let first = ConnectionLog(limit: 3, file: file)
        for number in 1...8 { first.append("\(number)") }
        first.append("key " + String(repeating: "aB", count: 16))
        #expect(try !String(contentsOf: file, encoding: .utf8).contains("aBaB"))

        // Ended by the system in the middle of a line.
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"date\":1".utf8))
        try handle.close()
        let second = ConnectionLog(limit: 3, file: file)
        #expect(second.entries.map(\.text) == ["7", "8", "key [hidden]"])
        second.append("9")
        second.append("10")
        #expect(ConnectionLog(limit: 3, file: file).entries.last?.text == "10")

        for _ in 0..<50 { second.append("x") }
        #expect(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").count <= 6)
        second.clear()
        #expect(ConnectionLog(file: file).entries.isEmpty)
    }

    @Test func everyProblemHasAdvice() {
        for status in [BluetoothStatus.bluetoothOff, .noPermission, .unsupported, .notFound, .busy] {
            #expect(status.advice != nil)
        }
    }

    @Test func recognizesTheStrapByName() {
        #expect(BluetoothTransport.isStrap("Amazfit Helio Strap"))
        #expect(BluetoothTransport.isStrap("Stuttgart"))
        #expect(!BluetoothTransport.isStrap("Amazfit Helio Ring"))
        #expect(!BluetoothTransport.isStrap(nil))
    }
}

@Test(.language(.english)) func theStateOfTheLinkInEnglish() {
    #expect(BluetoothStatus.notFound.title == "Strap not found")
    #expect(BluetoothStatus.bluetoothOff.advice == "Turn on Bluetooth and try again.")
}

@Test(.language(.polish)) func theStateOfTheLinkInPolish() {
    #expect(BluetoothStatus.notFound.title == "Nie znaleziono opaski")
}
