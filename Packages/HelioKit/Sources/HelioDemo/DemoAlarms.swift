import HelioProtocol

extension DemoData {
    /// What is set on the strap at the start of every scenario: a working day, the weekend, and one that rang.
    public var alarms: AlarmList {
        var list = AlarmList(limit: 10)
        for alarm in [
            StrapAlarm(hour: 6, minute: 30, days: .workWeek), StrapAlarm(hour: 8, minute: 0, days: .weekend),
            StrapAlarm(hour: 14, minute: 20, isEnabled: false),
        ] { _ = try? list.apply(.add(alarm)) }
        return list
    }
}
