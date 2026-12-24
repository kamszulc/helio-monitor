import Foundation
import HelioProtocol

/// What to do, from the command line. The key is never an argument.
enum ProbeCommand: Equatable {
    case permission
    case scan(seconds: Int)
    case info
    case alarms(showsValues: Bool)
    case live(seconds: Int, showsValues: Bool)
    /// `types` nil means every type the app reads.
    case fetch(types: [HistoryType]?, days: Int, folder: String)
    case inspect(folder: String)
    case compare(old: String, new: String)

    struct UsageError: Error, Equatable {
        let text: String
    }

    static let usage = """
        helio-probe permission                       state of the Bluetooth permission, without asking for it
        helio-probe scan [--seconds 10]
        helio-probe info                             versions, services, battery, history types
        helio-probe alarms [--show-values]           reads the list of alarms, changes nothing
        helio-probe live [--seconds 60] [--show-values]
        helio-probe fetch --type 72 --out FOLDER [--since 60]
                                                     one type (or 1,72,73), --since is in days
        helio-probe dump --out FOLDER [--since 60]   every type the app reads
        helio-probe inspect FOLDER                   parses saved data again
        helio-probe compare OLD NEW                  whether NEW still has everything from OLD

        Without --show-values nothing prints measurements or alarm times. The auth key is read from ~/.config/helio-monitor/auth_key.
        """

    init(_ arguments: [String]) throws(UsageError) {
        var options: [String: String] = [:]
        var words: [String] = []
        var rest = arguments[...]
        while let word = rest.popFirst() {
            if word == "--show-values" {
                options[word] = ""
            } else if word.hasPrefix("--") {
                guard let value = rest.popFirst() else { throw UsageError(text: "\(word) needs a value") }
                options[word] = value
            } else {
                words.append(word)
            }
        }
        func number(_ name: String, default standard: Int, in range: ClosedRange<Int>) throws(UsageError) -> Int {
            guard let text = options.removeValue(forKey: name) else { return standard }
            guard let value = Int(text), range.contains(value) else {
                throw UsageError(text: "\(name) must be from \(range.lowerBound) to \(range.upperBound)")
            }
            return value
        }
        func folder() throws(UsageError) -> String {
            guard let folder = options.removeValue(forKey: "--out") else { throw UsageError(text: "--out is missing") }
            return folder
        }

        guard let name = words.first else { throw UsageError(text: "no command") }
        let operands = words.dropFirst()
        var expected = 0
        switch name {
        case "permission": self = .permission
        case "scan": self = .scan(seconds: try number("--seconds", default: 10, in: 1...120))
        case "info": self = .info
        case "alarms": self = .alarms(showsValues: options.removeValue(forKey: "--show-values") != nil)
        case "live":
            let showsValues = options.removeValue(forKey: "--show-values") != nil
            self = .live(seconds: try number("--seconds", default: 60, in: 5...3600), showsValues: showsValues)
        case "fetch":
            guard let list = options.removeValue(forKey: "--type") else { throw UsageError(text: "--type is missing") }
            let codes = list.split(separator: ",").map { UInt8($0) }
            guard !codes.isEmpty, !codes.contains(nil) else {
                throw UsageError(text: "--type takes numbers from 0 to 255")
            }
            self = .fetch(
                types: codes.compactMap { $0.map(HistoryType.init) },
                days: try number("--since", default: 60, in: 1...400), folder: try folder())
        case "dump":
            self = .fetch(types: nil, days: try number("--since", default: 60, in: 1...400), folder: try folder())
        case "inspect":
            expected = 1
            guard let folder = operands.first else { throw UsageError(text: "inspect needs a folder") }
            self = .inspect(folder: folder)
        case "compare":
            expected = 2
            guard operands.count == 2, let old = operands.first, let new = operands.last else {
                throw UsageError(text: "compare needs two folders")
            }
            self = .compare(old: old, new: new)
        default:
            // Not repeated: it could be a key pasted by mistake.
            throw UsageError(text: "unknown command")
        }
        guard options.isEmpty, operands.count == expected else {
            throw UsageError(text: "too many arguments for \(name)")
        }
    }
}
