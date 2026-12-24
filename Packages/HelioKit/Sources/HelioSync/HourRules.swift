import HelioProtocol
import HelioStore

/// What a historical training was, by the hour it started at. Rather no answer than a guess.
struct HourRules {
    private let rules: [HourRule]

    init(_ rules: [HourRule]) { self.rules = rules }

    /// - Parameters:
    ///   - start: UTC epoch seconds.
    ///   - utcOffset: Seconds, as stored with the training.
    /// - Returns: Nil when no rule fits, or rules of different kinds do. The name is empty when the user gave none, or
    ///   when the rules that fit have different ones.
    func answer(at start: Int, utcOffset: Int) -> (kind: WorkoutKind, name: String)? {
        let minute = (start + utcOffset) / 60 % HourRule.minutesOfDay
        let fitting = rules.filter { $0.contains(minute) }
        guard let first = fitting.first, fitting.allSatisfy({ $0.kind == first.kind }) else { return nil }
        let names = Set(fitting.map(\.name).filter { !$0.isEmpty })
        return (first.kind, names.count == 1 ? names.first ?? "" : "")
    }
}

extension HelioDatabase {
    /// Name of the place in the rule a kind from the hour comes from. Nil: it has none.
    public func hourRuleName(ofTrainingAt start: Int, utcOffset: Int) async throws -> String? {
        HourRules(try await hourRules()).answer(at: start, utcOffset: utcOffset).flatMap {
            $0.name.isEmpty ? nil : $0.name
        }
    }
}
