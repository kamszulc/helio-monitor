import HelioProtocol
import Testing

@testable import helio_probe

@Suite struct ProbeCommandTests {
    private func parse(_ line: String) throws -> ProbeCommand {
        try ProbeCommand(line.split(separator: " ").map(String.init))
    }

    @Test func readsCommands() throws {
        #expect(try parse("permission") == .permission)
        #expect(try parse("scan") == .scan(seconds: 10))
        #expect(try parse("info") == .info)
        #expect(try parse("alarms") == .alarms(showsValues: false))
        #expect(try parse("alarms --show-values") == .alarms(showsValues: true))
        #expect(try parse("live") == .live(seconds: 60, showsValues: false))
        #expect(try parse("live --show-values --seconds 30") == .live(seconds: 30, showsValues: true))
        #expect(
            try parse("fetch --type 1,72 --since 1 --out d")
                == .fetch(types: [.activity, .sleep], days: 1, folder: "d"))
        #expect(try parse("dump --out d") == .fetch(types: nil, days: 60, folder: "d"))
        #expect(try parse("inspect d") == .inspect(folder: "d"))
        #expect(try parse("compare a b") == .compare(old: "a", new: "b"))
    }

    @Test(arguments: [
        "", "reset", "scan --seconds", "scan --seconds 0", "scan --seconds x", "scan more", "fetch --out d",
        "fetch --type 1", "fetch --type 300 --out d", "fetch --type , --out d", "dump", "inspect", "inspect a b",
        "compare a", "info --key 1", "info --show-values",
        "alarms 7:00", "alarms --add 7:00",
    ])
    func refusesOtherLines(_ line: String) {
        #expect(throws: ProbeCommand.UsageError.self) { try parse(line) }
    }

    /// A key pasted in the wrong place must not come back on the screen.
    @Test func doesNotRepeatWhatItDoesNotUnderstand() {
        let pasted = String(repeating: "0123456789abcdef", count: 2)
        for line in [pasted, "scan \(pasted)", "scan --seconds \(pasted)", "fetch --type \(pasted) --out d"] {
            #expect {
                try parse(line)
            } throws: { error in
                !"\(error)".contains(pasted)
            }
        }
        #expect(Probe.masked("key \(pasted)!") == "key [hidden]!")
        #expect(Probe.masked("services: 0x0015 0x0082*") == "services: 0x0015 0x0082*")
    }
}
