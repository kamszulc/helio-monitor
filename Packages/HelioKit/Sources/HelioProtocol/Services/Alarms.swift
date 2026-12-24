/// Days on which an alarm rings, as the strap counts them: Monday is the lowest bit.
public struct AlarmDays: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let everyDay = AlarmDays(rawValue: 0x7F)
    public static let workWeek = AlarmDays(rawValue: 0x1F)
    public static let weekend = AlarmDays(rawValue: 0x60)

    /// - Parameter index: 0 is Monday, 6 is Sunday.
    public static func day(_ index: Int) -> AlarmDays { AlarmDays(rawValue: 1 << UInt8(index)) }
}

/// One alarm of the strap. Everything the app does not understand is kept as the strap sent it and written back
/// unchanged with the next change of the alarm.
public struct StrapAlarm: Hashable, Codable, Sendable, Identifiable {
    private static let enabledFlag: UInt8 = 0x04
    /// The strap's own calendar of working days, which Zepp can choose instead of single days.
    private static let workdaysBit: UInt32 = 0x80
    /// Everything above belongs to nobody we know of.
    private static let knownDays: UInt32 = 0xFF

    /// The number under which the strap keeps the alarm. For a new alarm `AlarmList.apply` picks a free one.
    public internal(set) var id: UInt8 = 0
    public private(set) var hour: Int
    public private(set) var minute: Int
    var rawDays: UInt32 = 0
    var flags: UInt8 = 0
    /// Who set the alarm; Zepp writes 1.
    var source: UInt8 = 1
    var smartWakeup: UInt8 = 0

    /// A new alarm. Without days it rings once.
    public init(hour: Int, minute: Int, days: AlarmDays = [], isEnabled: Bool = true) {
        (self.hour, self.minute) = (0, 0)
        setTime(hour: hour, minute: minute)
        self.days = days
        self.isEnabled = isEnabled
    }

    public mutating func setTime(hour: Int, minute: Int) {
        precondition((0..<24).contains(hour) && (0..<60).contains(minute), "not a time of day")
        self.hour = hour
        self.minute = minute
    }

    public var isEnabled: Bool {
        get { flags & Self.enabledFlag != 0 }
        set { flags = newValue ? flags | Self.enabledFlag : flags & ~Self.enabledFlag }
    }

    /// Setting them also takes the alarm off the strap's calendar of working days.
    public var days: AlarmDays {
        get { AlarmDays(rawValue: UInt8(rawDays & UInt32(AlarmDays.everyDay.rawValue))) }
        set { rawDays = rawDays & ~Self.knownDays | UInt32(newValue.intersection(.everyDay).rawValue) }
    }

    public var followsWorkdayCalendar: Bool { rawDays & Self.workdaysBit != 0 }

    /// Switches itself off after it rang.
    public var ringsOnce: Bool { rawDays & Self.knownDays == 0 }
}

/// What the user wants to change. Alarms are given as the user saw them, so a change made elsewhere is noticed.
public enum AlarmChange: Equatable, Sendable {
    case add(StrapAlarm)
    case replace(StrapAlarm, with: StrapAlarm)
    case delete(StrapAlarm)
}

public enum AlarmError: Error, Equatable, Sendable {
    /// The strap has no room for another alarm.
    case limitReached
    /// The alarm is no longer what the user saw, for example it rang once and switched itself off. Nothing was sent.
    case changedOnStrap
    /// The strap accepted the change, but its list does not show it.
    case notSaved
    /// The strap describes its alarms in a way we do not know. Nothing was changed.
    case unknownFormat
}

/// All alarms of the strap and how many it can keep.
public struct AlarmList: Equatable, Codable, Sendable {
    public let limit: Int
    public private(set) var alarms: [StrapAlarm]

    public init(limit: Int, alarms: [StrapAlarm] = []) {
        self.limit = limit
        self.alarms = alarms
    }

    public var isFull: Bool { freeID == nil }

    /// Numbers from 1 come first: they are valid whether the strap counts from 0 or from 1.
    private var freeID: UInt8? {
        guard alarms.count < limit else { return nil }
        let used = Set(alarms.map(\.id))
        return (Array(1..<max(limit, 1)) + [0]).lazy.map(UInt8.init(clamping:)).first { !used.contains($0) }
    }

    /// Makes the change here, not on the strap, and returns the alarm it is about as it is sent to the strap.
    @discardableResult
    public mutating func apply(_ change: AlarmChange) throws(AlarmError) -> StrapAlarm {
        switch change {
        case .add(var alarm):
            guard let id = freeID else { throw .limitReached }
            alarm.id = id
            alarms.append(alarm)
            return alarm
        case .replace(let old, var new):
            guard let position = alarms.firstIndex(of: old) else { throw .changedOnStrap }
            new.id = old.id
            alarms[position] = new
            return new
        case .delete(let alarm):
            guard let position = alarms.firstIndex(of: alarm) else { throw .changedOnStrap }
            return alarms.remove(at: position)
        }
    }

    func alarm(_ id: UInt8) -> StrapAlarm? { alarms.first { $0.id == id } }
}

/// What the strap says about its alarms: `02 version limit titles [workdays] [smart]`.
public struct AlarmCapabilities: Equatable, Sendable {
    public let version: Int
    public let limit: Int
    /// Alarms have names. No such strap was seen; the Helio Strap has no screen.
    public let hasTitles: Bool

    init(version: Int, limit: Int, hasTitles: Bool) {
        self.version = version
        self.limit = limit
        self.hasTitles = hasTitles
    }

    init(reply: [UInt8]) throws(StrapError) {
        guard reply.count >= 4, reply[0] == AlarmCodec.version + 1 else {
            throw .malformedReply(endpoint: Endpoint.alarms)
        }
        self.init(version: Int(reply[1]), limit: Int(reply[2]), hasTitles: reply[3] == 1)
    }

    /// Names would change the size of every record, and a newer version could change anything.
    var isKnown: Bool { (1...3).contains(version) && !hasTitles }
}

/// Endpoint `0x000F`. Ported from unstrap's `Alarms.kt` (MIT). Each write carries one alarm. The command that
/// clears all alarms (`0B`) is left out on purpose.
enum AlarmCodec {
    static let version: UInt8 = 0x01
    static let add: UInt8 = 0x03
    static let delete: UInt8 = 0x05
    static let replace: UInt8 = 0x07
    static let list: UInt8 = 0x09
    /// Sent by the strap when its alarms change by themselves.
    static let changed: UInt8 = 0x0F

    static let versionRequest: [UInt8] = [version]
    static let listRequest: [UInt8] = [list]
    /// `flags index hour minute days(u32) source smartWakeup`
    static let recordSize = 10

    static func addRequest(_ alarm: StrapAlarm) -> [UInt8] { [add, 1] + record(alarm) }
    static func replaceRequest(_ alarm: StrapAlarm) -> [UInt8] { [replace, 1] + record(alarm) }
    static func deleteRequest(_ alarm: StrapAlarm) -> [UInt8] { [delete, 1, alarm.id] }

    static func isReply(_ payload: [UInt8], to request: [UInt8]) -> Bool {
        payload.first == request.first.map { $0 + 1 }
    }

    /// `<command + 1> 01`
    static func verify(_ reply: [UInt8]) throws(StrapError) {
        guard reply.count >= 2 else { throw .malformedReply(endpoint: Endpoint.alarms) }
        guard reply[1] == 1 else { throw .rejected(endpoint: Endpoint.alarms, status: reply[1]) }
    }

    /// `0A count record*`. A list that cannot be read to its last byte is refused whole: a change based on a part of
    /// it could overwrite an alarm.
    static func alarms(in reply: [UInt8]) throws(StrapError) -> [StrapAlarm] {
        guard let alarms = try? parse(reply), Set(alarms.map(\.id)).count == alarms.count else {
            throw .malformedReply(endpoint: Endpoint.alarms)
        }
        return alarms
    }

    private static func parse(_ reply: [UInt8]) throws -> [StrapAlarm]? {
        var reader = ByteReader(reply)
        guard try reader.u8() == list + 1 else { return nil }
        let count = Int(try reader.u8())
        guard reader.remaining == count * recordSize else { return nil }
        var alarms: [StrapAlarm] = []
        for _ in 0..<count {
            let flags = try reader.u8()
            let id = try reader.u8()
            let (hour, minute) = (Int(try reader.u8()), Int(try reader.u8()))
            guard hour < 24, minute < 60 else { return nil }
            var alarm = StrapAlarm(hour: hour, minute: minute)
            alarm.id = id
            alarm.flags = flags
            alarm.rawDays = try reader.u32()
            alarm.source = try reader.u8()
            alarm.smartWakeup = try reader.u8()
            alarms.append(alarm)
        }
        return alarms
    }

    private static func record(_ alarm: StrapAlarm) -> [UInt8] {
        var writer = ByteWriter()
        writer.append([alarm.flags, alarm.id, UInt8(alarm.hour), UInt8(alarm.minute)])
        writer.u32(alarm.rawDays)
        writer.append([alarm.source, alarm.smartWakeup])
        return writer.bytes
    }
}

extension StrapSession {
    public func readAlarmCapabilities() async throws -> AlarmCapabilities {
        try AlarmCapabilities(reply: await alarmRequest(AlarmCodec.versionRequest))
    }

    public func readAlarms() async throws -> AlarmList { try await oneAtATime { try await $0.alarmList() } }

    /// Changes one alarm and returns the list the strap has after that. The list is read before the change, so
    /// that no number in use is written to, and again after it. After an error the list may have changed anyway.
    public func change(_ change: AlarmChange) async throws -> AlarmList {
        try await oneAtATime { session in
            var expected = try await session.alarmList()
            let alarm = try expected.apply(change)
            let request =
                switch change {
                case .add: AlarmCodec.addRequest(alarm)
                case .replace: AlarmCodec.replaceRequest(alarm)
                case .delete: AlarmCodec.deleteRequest(alarm)
                }
            try AlarmCodec.verify(await session.alarmRequest(request))
            let list = try await session.alarmList()
            guard list.alarm(alarm.id) == expected.alarm(alarm.id) else { throw AlarmError.notSaved }
            return list
        }
    }

    /// An element each time the strap says that its alarms changed. Ends with the connection.
    public func alarmChanges() -> AsyncThrowingStream<Void, any Error> {
        let messages = messages(on: Endpoint.alarms)
        let (stream, continuation) = AsyncThrowingStream<Void, any Error>.makeStream()
        let relay = Task {
            do {
                for try await message in messages where message.first == AlarmCodec.changed { continuation.yield() }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in relay.cancel() }
        return stream
    }

    private func alarmList() async throws -> AlarmList {
        let capabilities = try await readAlarmCapabilities()
        guard capabilities.isKnown else {
            log("alarms: version \(capabilities.version), names \(capabilities.hasTitles), not supported")
            throw AlarmError.unknownFormat
        }
        let reply = try await alarmRequest(AlarmCodec.listRequest)
        return AlarmList(limit: capabilities.limit, alarms: try AlarmCodec.alarms(in: reply))
    }

    private func alarmRequest(_ payload: [UInt8]) async throws -> [UInt8] {
        try await request(Endpoint.alarms, payload) { AlarmCodec.isReply($0, to: payload) }
    }

    /// Two changes at the same time could pick the same free number.
    private func oneAtATime(
        _ work: @escaping @Sendable (StrapSession) async throws -> AlarmList
    ) async throws -> AlarmList {
        let previous = lastAlarmWork
        let current = Task {
            await previous?.value
            try Task.checkCancellation()
            return try await work(self)
        }
        lastAlarmWork = Task { _ = await current.result }
        return try await withTaskCancellationHandler {
            try await current.value
        } onCancel: {
            current.cancel()
        }
    }
}
