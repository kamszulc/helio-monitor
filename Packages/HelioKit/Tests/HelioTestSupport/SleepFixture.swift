@testable import HelioProtocol

/// A type 72 record as the strap writes it. Times are minutes from midnight of the day before.
package struct SleepFixture {
    package typealias Slot = (start: Int, stop: Int, kind: UInt8)

    package var time: Int
    package var belongTime: Int
    package var version: UInt8 = 2
    package var hasMain: UInt8 = 1
    package var main = (1410, 1860)
    package var bed = (1400, 1870)
    package var stages: [Slot] = [(1410, 1499, 4), (1500, 1859, 5)]
    /// Nil: as many as there are stages.
    package var stageCount: UInt8?
    package var hasNaps: UInt8?
    package var naps: [Slot] = []
    package var supportsREM: UInt8 = 1
    package var averageHeartRate: UInt8 = 58
    package var score: UInt8 = 84
    package var lengths = [90, 200, 80, 30]

    package var bytes: [UInt8] {
        var writer = ByteWriter()
        func i16(_ value: Int) { writer.u16(UInt16(truncatingIfNeeded: value)) }
        func slots(_ slots: [Slot]) {
            for index in 0..<50 {
                let slot: Slot = index < slots.count ? slots[index] : (0, 0, 0)
                i16(slot.start)
                i16(slot.stop)
                writer.u8(slot.kind)
            }
        }
        writer.u32(UInt32(time))
        writer.u32(UInt32(belongTime))
        writer.append([version, hasMain])
        [main.0, main.1, bed.0, bed.1].forEach(i16)
        writer.append([supportsREM, 1, hasNaps ?? (naps.isEmpty ? 0 : 1), averageHeartRate, score, 0])
        writer.append(Array(repeating: 0, count: 60))
        // The strap says 0 nap stages even when there are some.
        writer.append([stageCount ?? UInt8(stages.count), 0])
        slots(stages)
        slots(naps)
        lengths.forEach(i16)
        return writer.bytes
    }

    package init(time: Int, belongTime: Int, version: UInt8 = 2, hasMain: UInt8 = 1) {
        self.time = time
        self.belongTime = belongTime
        self.version = version
        self.hasMain = hasMain
    }
}
