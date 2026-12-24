import Foundation
import zlib

@testable import HelioProtocol

/// The history a `SimulatedStrap` holds and serves on `0x004B` and `historyData`, as unstrap docs/protocol/02
/// describes and firmware 3.25.0.3 does it: a START that was not closed with `03 01` blocks the next one, and
/// nothing is ever deleted.
///
///     let history = SimulatedHistory()
///     await history.set(.hrvRMSSD, records: [.init(time: 1_800_000_000, bytes: [...])])
///     await history.install(on: strap)
package actor SimulatedHistory {
    package struct Record: Equatable, Sendable {
        package let time: Int
        package let bytes: [UInt8]

        package init(time: Int, bytes: [UInt8]) {
            self.time = time
            self.bytes = bytes
        }
    }

    package struct Start: Equatable, Sendable {
        package let type: HistoryType
        package let since: Int
    }

    /// Something that goes wrong in one exchange.
    package enum Fault: Equatable, Sendable {
        /// START is refused with this status.
        case refuse(UInt8)
        case silentStart
        /// START is answered with exactly this.
        case startReply([UInt8])
        /// The size in the START reply is this much larger than the data.
        case oversized(by: Int)
        case dropPacket(Int)
        case doublePackets
        case wrongChecksum
        case noChecksum
        /// Only this many packets come, and no end of the transfer.
        case stall(afterPackets: Int)
        /// The transfer ends with this status.
        case endStatus(UInt8)
        /// The last packet comes after the announced end.
        case lateLastPacket
        /// The compressed data is cut in half; its checksum is right.
        case truncatedCompression
        /// The START reply says this time instead of the first record's.
        case headerTime(Int)
    }

    /// Records in one chunk.
    package var recordsPerChunk = 10
    /// Types whose chunks hold one record, whatever `recordsPerChunk` says.
    package var singleRecordTypes: Set<HistoryType> = []
    /// Data bytes in one packet.
    package var packetSize = 19
    package var compressedTypes: Set<HistoryType> = [.secondHeartRateV2]

    package private(set) var starts: [Start] = []
    /// START payloads as received.
    package private(set) var startPayloads: [[UInt8]] = []
    package private(set) var transferCount = 0
    package private(set) var acks: [[UInt8]] = []
    /// A START is waiting for its ACK.
    package private(set) var isOpen = false

    private var records: [HistoryType: [Record]] = [:]
    private var faults: [Fault?] = []
    private var fault: Fault?
    private var pending: [UInt8] = []

    package init() {}

    package func configure(_ change: @Sendable (isolated SimulatedHistory) -> Void) { change(self) }

    package func set(_ type: HistoryType, records: [Record]) {
        self.records[type] = records.sorted { $0.time < $1.time }
    }

    /// Each entry is for one START, in order; nil means that one goes well.
    package func inject(_ faults: Fault?...) { self.faults += faults }

    package func install(on strap: SimulatedStrap) async {
        await strap.respond(on: Endpoint.history) { [self] in await handle($0) }
    }

    private func handle(_ payload: [UInt8]) -> [SimulatedStrap.Outgoing] {
        switch payload.first {
        case 0x00: [reply([0x10, 0x00, 0x01] + versionData())]
        case 0x01: start(payload)
        case 0x02: transfer()
        case 0x03: acknowledge(payload)
        default: []
        }
    }

    private func reply(_ payload: [UInt8]) -> SimulatedStrap.Outgoing {
        .message(endpoint: Endpoint.history, payload: payload)
    }

    private func versionData() -> [UInt8] {
        var writer = ByteWriter()
        writer.append([0x03, 0x00])
        writer.u16(UInt16(records.count))
        for type in records.keys.sorted(by: { $0.rawValue < $1.rawValue }) { writer.append([type.rawValue, 0x01]) }
        return writer.bytes
    }

    private func start(_ payload: [UInt8]) -> [SimulatedStrap.Outgoing] {
        guard payload.count == 11, let since = HistoryTime(bytes: Array(payload[2..<10])) else {
            return [reply([0x10, 0x01, HistoryStatus.invalidParameter.rawValue])]
        }
        let type = HistoryType(rawValue: payload[1])
        startPayloads.append(payload)
        starts.append(Start(type: type, since: since.epochSeconds))
        fault = faults.isEmpty ? nil : faults.removeFirst()
        guard !isOpen else { return [reply([0x10, 0x01, HistoryStatus.invalidState.rawValue])] }
        switch fault {
        case .refuse(let status): return [reply([0x10, 0x01, status])]
        case .silentStart: return []
        case .startReply(let bytes): return [reply(bytes)]
        default: break
        }

        isOpen = true
        let chunk = records[type, default: []].filter { $0.time >= since.epochSeconds }
            .prefix(singleRecordTypes.contains(type) ? 1 : recordsPerChunk)
        let data = chunk.flatMap(\.bytes)
        var size = type.sizeCountsRecords ? chunk.count : data.count
        if case .oversized(let extra) = fault { size += extra }
        var time = chunk.first?.time ?? since.epochSeconds
        if case .headerTime(let other) = fault { time = other }
        let isCompressed = compressedTypes.contains(type)
        pending = isCompressed ? Self.compress(data) : data
        if fault == .truncatedCompression { pending = Array(pending.prefix(pending.count / 2)) }

        let zone = TimeZone(secondsFromGMT: since.utcOffset) ?? .gmt
        var writer = ByteWriter()
        writer.append([0x10, 0x01, 0x01])
        writer.u32(UInt32(size))
        writer.append(HistoryTime(epochSeconds: time, timeZone: zone).bytes)
        writer.u8(isCompressed ? 1 : 0)
        return [reply(writer.bytes)]
    }

    private func transfer() -> [SimulatedStrap.Outgoing] {
        transferCount += 1
        guard isOpen else { return [reply([0x10, 0x02, HistoryStatus.invalidState.rawValue])] }
        var packets = stride(from: 0, to: pending.count, by: packetSize).enumerated().map { index, offset in
            [UInt8(truncatingIfNeeded: index)] + pending[offset..<min(offset + packetSize, pending.count)]
        }
        var end: [UInt8] = [0x10, 0x02, 0x01]
        var writer = ByteWriter()
        writer.u32(CRC32.checksum(pending) ^ (fault == .wrongChecksum ? 1 : 0))
        if fault != .noChecksum { end += writer.bytes }
        var late: [[UInt8]] = []
        switch fault {
        case .dropPacket(let index): packets.remove(at: index)
        case .doublePackets: packets = packets.flatMap { [$0, $0] }
        case .lateLastPacket: late = [packets.removeLast()]
        case .stall(let count): return packets.prefix(count).map { .notification(.historyData, $0) }
        case .endStatus(let status): end = [0x10, 0x02, status]
        default: break
        }
        return packets.map { .notification(.historyData, $0) } + [reply(end)]
            + late.map { .notification(.historyData, $0) }
    }

    private func acknowledge(_ payload: [UInt8]) -> [SimulatedStrap.Outgoing] {
        acks.append(payload)
        // A bare `03` is ignored.
        guard payload.count == 2 else { return [] }
        isOpen = false
        return [reply([0x10, 0x03, 0x01])]
    }

    package static func compress(_ data: [UInt8]) -> [UInt8] {
        var size = compressBound(UInt(data.count))
        var output = [UInt8](repeating: 0, count: Int(size))
        precondition(zlib.compress(&output, &size, data, UInt(data.count)) == Z_OK)
        return Array(output.prefix(Int(size)))
    }
}
