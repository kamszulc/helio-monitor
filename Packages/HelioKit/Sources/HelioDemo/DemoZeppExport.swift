import Foundation
import HelioProtocol

/// A made-up Zepp account export, for tests and screenshots. Its columns are those that people described; it says
/// nothing about how a real one looks.
public struct DemoZeppExport: Sendable {
    /// The last day in it.
    public let last: CalendarDay
    public let days: Int
    let timeZone: TimeZone

    public init(last: CalendarDay, days: Int, timeZone: TimeZone = .current) {
        self.last = last
        self.days = days
        self.timeZone = timeZone
    }

    /// Paths and contents.
    public var files: [String: String] {
        var activity = "date,steps,distance,runDistance,calories\n"
        var sleep = "\u{FEFF}date,deepSleepTime,shallowSleepTime,wakeTime,start,stop,REMTime,naps\n"
        var stages = "date,time,stage,hr,respiratory_rate\n"
        var heartRate = "date,time,heartRate\n"
        var sport =
            "type,startTime,sportTime(s),maxPace(/meter),minPace(/meter),distance(m),avgPace(/meter),calories(kcal)\n"
        for number in last.number - days + 1...last.number {
            let day = CalendarDay(number: number)
            let midnight = self.midnight(day)
            let change = number * 7 % 23
            activity += "\(day),\(6000 + change * 260),\(4300 + change * 190),0,\(180 + change * 7)\n"

            // 23:20 to 06:40.
            let start = midnight - 2400
            sleep += "\(day),95,250,15,\(utc(start)),\(utc(start + 26_400)),80,\n"
            for minute in 0..<440 {
                let stage = minute < 95 ? "DEEP" : minute < 345 ? "LIGHT" : minute < 425 ? "REM" : "WAKE"
                stages += "\(day),\(clock(start + minute * 60)),\(stage),\(52 + (minute + change) % 9),14\n"
            }
            for minute in stride(from: 400, to: 1400, by: 5) {
                heartRate += "\(day),\(clock(midnight + minute * 60)),\(68 + (minute + change) % 30)\n"
            }
            // Mondays, Wednesdays and Fridays; 1970 began on a Thursday.
            switch (number + 3) % 7 {
            case 0: sport += "16,\(utc(midnight + 16 * 3600 + 1200)),5100,0,0,0,0,\(560 + change * 4)\n"
            case 2: sport += "52,\(utc(midnight + 11 * 3600)),3600,0,0,0,0,\(310 + change * 3)\n"
            case 4:
                sport += "1,\(utc(midnight + 12 * 3600)),2400,0.33,0.41,\(6400 + change * 40).5,0.37,\(420 + change)\n"
            default: break
            }
        }
        return [
            "ACTIVITY/ACTIVITY_1.csv": activity, "SLEEP/SLEEP_1.csv": sleep, "SLEEP_MINUTE/SLEEP_MINUTE_1.csv": stages,
            "HEARTRATE_AUTO/HEARTRATE_AUTO_1.csv": heartRate, "SPORT/SPORT_1.csv": sport,
            "BODY/BODY_1.csv": "time,weight,height,bmi\n\(utc(midnight(last))),78,180,24.1\n",
        ]
    }

    /// Writes the files into a folder, which is made when it is not there.
    public func write(to folder: URL) throws {
        for (path, text) in files {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }

    private func midnight(_ day: CalendarDay) -> Int {
        let noon = day.number * 86_400 + 43_200
        let offset = timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(noon)))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let start = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(noon - offset)))
        return Int(start.timeIntervalSince1970)
    }

    private func clock(_ time: Int) -> String {
        let local = time + timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(time)))
        return Self.clock(local)
    }

    private static func clock(_ local: Int) -> String {
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return two(local % 86_400 / 3600) + ":" + two(local % 3600 / 60)
    }

    private func utc(_ time: Int) -> String {
        "\(CalendarDay(number: time / 86_400)) \(Self.clock(time)):00+0000"
    }
}
