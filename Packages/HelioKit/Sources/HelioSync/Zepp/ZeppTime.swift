import Foundation
import HelioProtocol

/// Dates and times as exports write them. Foundation is too slow for a million rows and too forgiving.
struct ZeppTime {
    /// Of the phone. The export does not say in which zone its local times are.
    let timeZone: TimeZone
    private var offsets: [Int: Int] = [:]

    init(timeZone: TimeZone) { self.timeZone = timeZone }

    /// "2026-01-31", also with dots or slashes. Nil for a day that is not in the calendar.
    static func day(_ text: String) -> CalendarDay? {
        let parts = numbers(text.utf8, separators: "-/.")
        guard let parts, parts.count == 3, parts[0] >= 1970, parts[0] < 3000, (1...12).contains(parts[1]),
            (1...31).contains(parts[2])
        else { return nil }
        let day = CalendarDay(year: parts[0], month: parts[1], day: parts[2])
        // The calendar turns 31 February into a day of March.
        return CalendarDay(number: day.number) == day ? day : nil
    }

    /// "7:05", "07:05:30" in seconds since midnight.
    static func clock(_ text: some StringProtocol) -> Int? {
        let whole = text.utf8.prefix { $0 != UInt8(ascii: ".") }
        guard let parts = numbers(whole, separators: ":"), (2...3).contains(parts.count), parts[0] < 24, parts[1] < 60
        else { return nil }
        let seconds = parts.count == 3 ? parts[2] : 0
        return seconds < 60 ? parts[0] * 3600 + parts[1] * 60 + seconds : nil
    }

    /// Nil when anything but digits is between the separators.
    private static func numbers(_ text: some Collection<UInt8>, separators: StaticString) -> [Int]? {
        var numbers = [0]
        var digits = 0
        for byte in text {
            if byte >= 48, byte < 58 {
                digits += 1
                guard digits <= 4 else { return nil }
                numbers[numbers.count - 1] = numbers[numbers.count - 1] * 10 + Int(byte) - 48
            } else {
                let isSeparator = separators.withUTF8Buffer { $0.contains(byte) }
                guard isSeparator, digits > 0 else { return nil }
                numbers.append(0)
                digits = 0
            }
        }
        return digits > 0 ? numbers : nil
    }

    /// A moment in UTC epoch seconds: "2026-01-31 07:05:00+0000", "2026-01-31T07:05:00Z", or seconds or milliseconds
    /// since 1970. Without an offset it is local.
    mutating func moment(_ text: String) -> Int? {
        if text.count >= 10, let number = Int(text) {
            return number >= 100_000_000_000 ? number / 1000 : number
        }
        guard let split = text.firstIndex(where: { $0 == " " || $0 == "T" }), let day = Self.day(String(text[..<split]))
        else { return nil }
        var rest = text[text.index(after: split)...]
        var offset: Int?
        if rest.last == "Z" {
            offset = 0
            rest = rest.dropLast()
        } else if let sign = rest.lastIndex(where: { $0 == "+" || $0 == "-" }) {
            let digits = rest[rest.index(after: sign)...].filter { $0 != ":" }
            guard let value = Int(digits), digits.count == 4 || digits.count == 2 else { return nil }
            let minutes = digits.count == 4 ? value / 100 * 60 + value % 100 : value * 60
            guard minutes <= 14 * 60 else { return nil }
            offset = (rest[sign] == "-" ? -60 : 60) * minutes
            rest = rest[..<sign]
        }
        while rest.last == " " { rest = rest.dropLast() }
        guard let clock = Self.clock(rest) else { return nil }
        if let offset { return day.number * 86_400 + clock - offset }
        return local(day, clock)
    }

    /// Nil for a time the clocks skipped in spring. One that came twice in autumn is the earlier unless `isSecond`.
    mutating func local(_ day: CalendarDay, _ clock: Int, isSecond: Bool = false) -> Int? {
        let wall = day.number * 86_400 + clock
        let found = Set([utcOffset(at: wall - 86_400), utcOffset(at: wall + 86_400)])
            .map { wall - $0 }.filter { utcOffset(at: $0) == wall - $0 }.sorted()
        return isSecond ? found.last : found.first
    }

    /// In seconds.
    mutating func utcOffset(at time: Int) -> Int {
        // Clocks change on whole quarters.
        let quarter = time / 900
        if let known = offsets[quarter] { return known }
        let offset = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(quarter * 900)))
        offsets[quarter] = offset
        return offset
    }
}
