/// Joins the packets of one transfer, `index u8, data...`. Indexes start at 0 and wrap after 255.
/// Ported from unstrap's `FetchAssembler.kt` and `GdspClient.kt` (MIT).
struct HistoryAssembler {
    private(set) var bytes: [UInt8] = []
    private let maximumSize: Int
    private var nextIndex: UInt8 = 0
    private var lastPacket: [UInt8]?

    init(maximumSize: Int) { self.maximumSize = maximumSize }

    /// An exact repetition of the last packet is ignored.
    mutating func append(_ packet: [UInt8]) throws(HistoryError) {
        guard let index = packet.first, packet != lastPacket else { return }
        guard index == nextIndex else { throw .packetGap(expected: nextIndex, received: index) }
        guard bytes.count + packet.count - 1 <= maximumSize else { throw .tooLarge }
        bytes += packet[1...]
        lastPacket = packet
        nextIndex &+= 1
    }
}
