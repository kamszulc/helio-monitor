import Dispatch
import Foundation
import HelioProtocol

/// `StrapTransport` over CoreBluetooth, for iOS and macOS. Holds one link at a time and can connect again.
///
/// The first `connect()` creates the CoreBluetooth manager, which makes the system ask for permission.
/// The actor runs on the manager's queue, so events are handled in order and without extra hops.
public actor BluetoothTransport: StrapTransport {
    /// Together shorter than `StrapSession.Timeouts.connect`, so that the user learns the real reason.
    public struct Timeouts: Sendable {
        /// Until the strap shows up; for a remembered strap, until it answers.
        public var search: Duration = .seconds(15)
        /// Until a strap that was seen accepts the connection.
        public var connect: Duration = .seconds(10)
        public var discovery: Duration = .seconds(10)
        /// One write, read or change of notifications, with the time spent in the queue.
        public var operation: Duration = .seconds(10)
        /// How long a new connection waits until the system has closed the previous one.
        public var disconnect: Duration = .seconds(3)

        public init() {}
    }

    /// One connection attempt and, if it succeeds, the connection.
    private final class Link {
        enum Connection { case none, requested, connected, ended }

        let notifications: AsyncThrowingStream<StrapNotification, any Error>.Continuation
        var device: UUID?
        var connection = Connection.none
        var usesRadio = false
        var characteristics: Set<StrapCharacteristic> = []
        /// The channel is subscribed and the session may use the link.
        var isOpen = false
        /// Set once, when the link is over.
        var failure: (any Error)?

        init(_ notifications: AsyncThrowingStream<StrapNotification, any Error>.Continuation) {
            self.notifications = notifications
        }
    }

    /// The connection attempt waiting for an event.
    private struct Waiter {
        let id: Int
        /// True when the event ended the waiting.
        let handle: (RadioEvent) -> Bool
        let fail: (any Error) -> Void
    }

    private final class Operation {
        enum Kind: Equatable {
            case write([UInt8])
            case read
            case notifications(Bool)
        }

        let id: Int
        let kind: Kind
        let characteristic: StrapCharacteristic
        /// Nil once the caller was cancelled.
        var continuation: CheckedContinuation<[UInt8], any Error>?
        /// CoreBluetooth has it. From now on it must be waited for, or its answer would be taken for the
        /// next operation's.
        var isStarted = false
        var timer: Task<Void, Never>?

        init(
            id: Int, kind: Kind, characteristic: StrapCharacteristic,
            continuation: CheckedContinuation<[UInt8], any Error>
        ) {
            self.id = id
            self.kind = kind
            self.characteristic = characteristic
            self.continuation = continuation
        }
    }

    private let queue = DispatchSerialQueue(label: AppIdentifiers.current.bluetoothQueue)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let memory: StrapMemory
    private let timeouts: Timeouts
    private let clock: any Clock<Duration>
    /// Gets steps and errors; never values, names of other devices or identifiers.
    private let log: @Sendable (String) -> Void
    private let makeCentral: MakeRadioCentral
    /// Keep a connection to the remembered strap pending until it comes into range.
    private let waitsForRememberedStrap: Bool

    private var central: (any RadioCentral)?
    private var radioState = RadioState.unknown
    private var link: Link?
    /// Devices we disconnected from and the system has not confirmed yet.
    private var closing: Set<UUID> = []
    /// Connected by an earlier launch of the app. Its session keys are gone, so the link is of no use.
    private var leftovers: Set<UUID> = []
    private var waiter: Waiter?
    /// Only the first one is in progress: CoreBluetooth reports results without saying of which call.
    private var operations: [Operation] = []
    private var lastID = 0

    public private(set) var status = BluetoothStatus.disconnected
    private var observers: [Int: AsyncStream<BluetoothStatus>.Continuation] = [:]

    /// - Parameters:
    ///   - waitsForRememberedStrap: `connect()` does not give up when the remembered strap is out of range. After
    ///     `Timeouts.search` the status becomes `notFound`, but the connection stays pending; iOS completes it also
    ///     while the app is suspended. Use it with `StrapSession.Timeouts.connect` nil.
    ///   - restoreIdentifier: Lets iOS start the app again when the pending connection succeeds. Always the same
    ///     one, and only one transport may use it. Then call `connect()` soon after every launch.
    public init(
        memory: StrapMemory = .userDefaults(), timeouts: Timeouts = Timeouts(), waitsForRememberedStrap: Bool = false,
        restoreIdentifier: String? = nil, log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.init(
            memory: memory, timeouts: timeouts, waitsForRememberedStrap: waitsForRememberedStrap,
            clock: ContinuousClock(), log: log
        ) {
            CoreBluetoothCentral(queue: $0, restoreIdentifier: restoreIdentifier, handler: $1)
        }
    }

    init(
        memory: StrapMemory, timeouts: Timeouts = Timeouts(), waitsForRememberedStrap: Bool = false,
        clock: any Clock<Duration>, log: @escaping @Sendable (String) -> Void, makeCentral: @escaping MakeRadioCentral
    ) {
        self.memory = memory
        self.timeouts = timeouts
        self.waitsForRememberedStrap = waitsForRememberedStrap
        self.clock = clock
        self.log = log
        self.makeCentral = makeCentral
    }

    // MARK: - Status and the remembered strap

    /// The current status and then every change. A slow reader gets only the newest one.
    public func statuses() -> AsyncStream<BluetoothStatus> {
        let (stream, continuation) = AsyncStream<BluetoothStatus>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let id = newID()
        observers[id] = continuation
        continuation.yield(status)
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in await self?.removeObserver(id) }
        }
        return stream
    }

    private func removeObserver(_ id: Int) { observers[id] = nil }

    private func setStatus(_ new: BluetoothStatus) {
        guard new != status else { return }
        status = new
        for observer in observers.values { observer.yield(new) }
    }

    /// From now on only the strap connected at the moment is looked for. Call it once the strap accepted the
    /// key: before that it could be somebody else's strap. `StrapConnector` does it.
    public func rememberStrap() {
        guard let link, link.isOpen, let device = link.device, memory.load() != device else { return }
        memory.save(device)
        log("strap remembered")
    }

    /// The next connection takes any strap in range, for example after the strap was replaced.
    public func forgetStrap() { memory.save(nil) }

    /// Listens for straps for the whole `duration`, without connecting. Ends the current link, if there is one.
    public func scan(for duration: Duration) async throws -> [StrapSighting] {
        if let link { close(link, StrapError.notConnected) }
        let link = Link(AsyncThrowingStream<StrapNotification, any Error>.makeStream().continuation)
        self.link = link
        defer { close(link, StrapError.notConnected) }
        let central = central ?? startCentral()
        try await waitForRadio(link)
        link.usesRadio = true
        setStatus(.searching)

        let remembered = memory.load()
        var straps: [UUID: StrapSighting] = [:]
        for device in central.systemConnectedDevices() where Self.isStrap(device.name) {
            straps[device.id] = StrapSighting(isRemembered: device.id == remembered, isConnectedToSystem: true)
        }
        // Names can come later than the first report, so everything is counted until the end.
        var strapIDs = Set(straps.keys)
        var heard: [UUID: (count: Int, signal: Int, service: Bool)] = [:]
        defer { central.stopScan() }
        do {
            try await event(
                on: link, within: duration, orThrow: .notFound, after: { central.startScan() },
                matching: { event -> Void? in
                    guard case .found(let device, let signal) = event else { return nil }
                    if Self.isStrap(device.name) { strapIDs.insert(device.id) }
                    let before = heard[device.id]
                    heard[device.id] = (
                        (before?.count ?? 0) + 1, signal, before?.service == true || device.advertisesMainService
                    )
                    return nil
                })
        } catch BluetoothError.notFound {
            // The time is up.
        }
        for id in strapIDs {
            guard let found = heard[id] else { continue }
            var strap = straps[id] ?? StrapSighting(isRemembered: id == remembered, isConnectedToSystem: false)
            strap.advertisements = found.count
            strap.signal = found.signal
            strap.advertisesMainService = found.service
            straps[id] = strap
        }
        log("scan ended, straps: \(straps.count)")
        return straps.values.sorted { $0.advertisements > $1.advertisements }
    }

    // MARK: - StrapTransport

    public var maximumWriteLength: Int {
        guard let central, let link, link.isOpen else { return 20 }
        return central.maximumWriteLength
    }

    /// Ends the previous link, if there is one.
    public func connect() async throws -> AsyncThrowingStream<StrapNotification, any Error> {
        if let link { close(link, StrapError.notConnected) }
        let (stream, continuation) = AsyncThrowingStream<StrapNotification, any Error>.makeStream()
        let link = Link(continuation)
        self.link = link
        do {
            try await open(link)
            try Task.checkCancellation()
            if let failure = link.failure { throw failure }
        } catch {
            close(link, error)
            throw link.failure ?? error
        }
        link.isOpen = true
        log("link open, up to \(maximumWriteLength) bytes per write")
        setStatus(.connected)
        return stream
    }

    public func disconnect() {
        if let link { close(link, StrapError.notConnected) }
    }

    public func write(_ value: [UInt8], to characteristic: StrapCharacteristic) async throws {
        _ = try await perform(.write(value), on: characteristic, of: openLink())
    }

    public func read(_ characteristic: StrapCharacteristic) async throws -> [UInt8] {
        try await perform(.read, on: characteristic, of: openLink())
    }

    public func setNotifications(_ enabled: Bool, for characteristic: StrapCharacteristic) async throws {
        _ = try await perform(.notifications(enabled), on: characteristic, of: openLink())
    }

    private func openLink() throws -> Link {
        guard let link, link.isOpen else { throw StrapError.connectionLost }
        return link
    }

    // MARK: - Connecting

    private func open(_ link: Link) async throws {
        let central = central ?? startCentral()
        try await waitForRadio(link)
        link.usesRadio = true
        setStatus(.searching)
        for device in leftovers {
            closing.insert(device)
            central.cancelConnection(to: device)
        }
        leftovers = []
        if !closing.isEmpty { try await waitForPreviousLink(link) }

        let (device, wasSeen) = try await findStrap(link, central)
        link.device = device
        link.connection = .requested
        if wasSeen { setStatus(.connecting) }
        let staysPending = !wasSeen && waitsForRememberedStrap
        let hint = staysPending ? hintThatNotFound() : nil
        defer { hint?.cancel() }
        try await event(
            on: link, within: staysPending ? nil : wasSeen ? timeouts.connect : timeouts.search,
            orThrow: wasSeen ? BluetoothError.busy : .notFound, after: { central.connect(to: device) },
            matching: { event -> Void? in
                switch event {
                case .connected(device): return ()
                case .failedToConnect(device, _): throw BluetoothError.busy
                default: return nil
                }
            })
        setStatus(.connecting)

        link.characteristics = try await event(
            on: link, within: timeouts.discovery, orThrow: BluetoothError.busy,
            after: { central.discoverCharacteristics() },
            matching: { event -> Set<StrapCharacteristic>? in
                guard case .characteristics(let found, let failure) = event else { return nil }
                if failure != nil { throw BluetoothError.busy }
                return found
            })
        guard link.characteristics.isSuperset(of: [.channelControl, .channelData]) else {
            throw BluetoothError.unexpectedDevice
        }
        for characteristic in [StrapCharacteristic.channelControl, .channelData] {
            _ = try await perform(.notifications(true), on: characteristic, of: link)
        }
    }

    /// The user should learn that the strap is not in range, although the connection stays pending.
    private func hintThatNotFound() -> Task<Void, Never> {
        Task { [clock, timeouts, weak self] in
            guard (try? await clock.sleep(for: timeouts.search)) != nil else { return }
            await self?.showNotFound()
        }
    }

    private func showNotFound() {
        guard let link, link.connection == .requested, status == .searching else { return }
        log("the strap is not in range, still waiting")
        setStatus(.notFound)
    }

    private func startCentral() -> any RadioCentral {
        let central = makeCentral(queue) { [weak self] event in
            self?.assumeIsolated { $0.handle(event) }
        }
        self.central = central
        return central
    }

    /// Without a limit of its own: the user may be reading the permission question.
    private func waitForRadio(_ link: Link) async throws {
        func isReady(_ state: RadioState) throws -> Void? {
            if let error = Self.error(for: state) { throw error }
            return state == .poweredOn ? () : nil
        }
        if try isReady(radioState) != nil { return }
        try await event(on: link, within: nil, orThrow: BluetoothError.notFound) { event -> Void? in
            guard case .state(let state) = event else { return nil }
            return try isReady(state)
        }
    }

    /// A late "disconnected" of the previous link must not be taken for the end of the new one.
    private func waitForPreviousLink(_ link: Link) async throws {
        do {
            try await event(on: link, within: timeouts.disconnect, orThrow: BluetoothError.operationTimedOut) {
                [self] _ -> Void? in closing.isEmpty ? () : nil
            }
        } catch BluetoothError.operationTimedOut {
            closing = []
        }
    }

    /// The remembered strap, a strap the system is connected to already, or the first one that shows up.
    /// `wasSeen` is false when it is not known yet whether the strap is in range.
    private func findStrap(_ link: Link, _ central: any RadioCentral) async throws -> (UUID, wasSeen: Bool) {
        if let remembered = memory.load(), central.canConnect(to: remembered) {
            log("connecting to the remembered strap")
            return (remembered, false)
        }
        if let device = central.systemConnectedDevices().first(where: { Self.isStrap($0.name) }) {
            log("the system is connected to the strap already")
            return (device.id, true)
        }
        log("scanning")
        defer { central.stopScan() }
        return try await event(
            on: link, within: timeouts.search, orThrow: BluetoothError.notFound, after: { central.startScan() },
            matching: { [log] event -> (UUID, wasSeen: Bool)? in
                guard case .found(let device, let signal) = event, Self.isStrap(device.name) else { return nil }
                log("strap found, signal \(signal) dBm")
                return (device.id, true)
            })
    }

    /// The service alone is not enough: other Huami and Xiaomi bands have it too.
    static func isStrap(_ name: String?) -> Bool {
        guard let name = name?.lowercased() else { return false }
        return name.hasPrefix("amazfit helio strap") || name.hasPrefix("stuttgart")
    }

    private static func error(for state: RadioState) -> BluetoothError? {
        switch state {
        case .poweredOn, .unknown: nil
        case .poweredOff: .bluetoothOff
        case .unauthorized: .noPermission
        case .unsupported: .unsupported
        }
    }

    /// Waits until `match` returns a value or throws. It sees only events that come after this call.
    private func event<Value: Sendable>(
        on link: Link, within limit: Duration?, orThrow timeoutError: BluetoothError, after start: () -> Void = {},
        matching match: @escaping (RadioEvent) throws -> Value?
    ) async throws -> Value {
        if let failure = link.failure { throw failure }
        let id = newID()
        start()
        let timer = limit.map { limit in
            Task { [clock, weak self] in
                try await clock.sleep(for: limit)
                await self?.failWaiter(id, timeoutError)
            }
        }
        defer { timer?.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter = Waiter(
                    id: id,
                    handle: { event in
                        do {
                            guard let value = try match(event) else { return false }
                            continuation.resume(returning: value)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                        return true
                    },
                    fail: { continuation.resume(throwing: $0) })
            }
        } onCancel: {
            Task { await self.failWaiter(id, CancellationError()) }
        }
    }

    private func failWaiter(_ id: Int, _ error: any Error) {
        guard let waiter, waiter.id == id else { return }
        self.waiter = nil
        waiter.fail(error)
    }

    // MARK: - Closing

    private func close(_ link: Link, _ error: any Error) {
        guard link.failure == nil else { return }
        link.failure = error
        self.link = nil
        if let device = link.device, let central {
            if link.connection == .connected { closing.insert(device) }
            if link.connection != .ended { central.cancelConnection(to: device) }
        }
        let isDeliberate = error is CancellationError || error as? StrapError == .notConnected
        log(isDeliberate ? "link closed" : "link closed: \(error)")
        if let waiter {
            self.waiter = nil
            waiter.fail(error)
        }
        let abandoned = operations
        operations = []
        for operation in abandoned {
            operation.timer?.cancel()
            operation.continuation?.resume(throwing: error)
        }
        link.notifications.finish(throwing: isDeliberate ? nil : error)
        setStatus(BluetoothStatus(after: error))
    }

    // MARK: - Events

    private func handle(_ event: RadioEvent) {
        switch event {
        case .restored(let connected):
            log("restored by the system, connected straps: \(connected.count)")
            leftovers = connected
        case .state(let state): radioStateChanged(to: state)
        case .connected(let id):
            if let link, link.device == id, link.connection == .requested { link.connection = .connected }
        case .disconnected(let id, let failure): disconnected(id, failure)
        case .failedToConnect(_, let failure): log("connection failed: \(failure)")
        case .characteristics(_, let failure):
            if let failure { log("discovery failed: \(failure)") }
        case .notificationsChanged(let characteristic, let failure):
            finishOperation(on: characteristic, failure: failure) {
                if case .notifications = $0 { true } else { false }
            }
        case .wrote(let characteristic, let failure):
            finishOperation(on: characteristic, failure: failure) { if case .write = $0 { true } else { false } }
        case .value(let characteristic, let value, let failure):
            let wasRead = finishOperation(on: characteristic, value: value, failure: failure) { $0 == .read }
            if !wasRead, failure == nil {
                link?.notifications.yield(StrapNotification(characteristic: characteristic, value: value))
            }
        case .readyToWrite: startOperations()
        case .found: break
        }
        // Last, because the waiter may depend on what changed above.
        if let waiter, waiter.handle(event) { self.waiter = nil }
    }

    private func radioStateChanged(to state: RadioState) {
        radioState = state
        log("Bluetooth state: \(state)")
        guard state != .poweredOn else {
            if link == nil, status == .bluetoothOff || status == .noPermission { setStatus(.disconnected) }
            return
        }
        // The system drops all connections without reporting each of them.
        closing = []
        leftovers = []
        let error = Self.error(for: state)
        if let link {
            // An attempt still waiting for the radio gets the event itself.
            if link.usesRadio {
                link.connection = .ended
                close(link, error ?? StrapError.connectionLost)
            }
        } else if let error {
            setStatus(BluetoothStatus(after: error))
        }
    }

    private func disconnected(_ id: UUID, _ failure: String?) {
        leftovers.remove(id)
        if closing.remove(id) != nil { return }
        guard let link, link.device == id, link.connection == .connected else { return }
        log("disconnected: \(failure ?? "no reason")")
        link.connection = .ended
        close(link, link.isOpen ? StrapError.connectionLost : BluetoothError.busy)
    }

    // MARK: - Operations

    private func perform(
        _ kind: Operation.Kind, on characteristic: StrapCharacteristic, of link: Link
    ) async throws -> [UInt8] {
        if let failure = link.failure { throw failure }
        guard link.characteristics.contains(characteristic) else {
            throw BluetoothError.missingCharacteristic(characteristic)
        }
        let id = newID()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let operation = Operation(
                    id: id, kind: kind, characteristic: characteristic, continuation: continuation)
                operations.append(operation)
                startOperations()
                guard operations.contains(where: { $0.id == id }) else { return }
                operation.timer = Task { [clock, timeouts, weak self] in
                    guard (try? await clock.sleep(for: timeouts.operation)) != nil else { return }
                    await self?.operationExpired(id)
                }
            }
        } onCancel: {
            Task { await self.cancelOperation(id) }
        }
    }

    private func startOperations() {
        guard let central else { return }
        while let operation = operations.first, !operation.isStarted {
            switch operation.kind {
            case .write(let value):
                let withResponse = central.needsResponse(operation.characteristic)
                guard withResponse || central.canWriteWithoutResponse else { return }
                central.write(value, to: operation.characteristic, withResponse: withResponse)
                if !withResponse {
                    finishFirstOperation(.success([]))
                    continue
                }
            case .read: central.read(operation.characteristic)
            case .notifications(let enabled): central.setNotifications(enabled, for: operation.characteristic)
            }
            operation.isStarted = true
        }
    }

    /// False when the event does not belong to the operation in progress.
    @discardableResult
    private func finishOperation(
        on characteristic: StrapCharacteristic, value: [UInt8] = [], failure: String?,
        where matches: (Operation.Kind) -> Bool
    ) -> Bool {
        guard let operation = operations.first, operation.isStarted, operation.characteristic == characteristic,
            matches(operation.kind)
        else { return false }
        if let failure { log("operation on \(characteristic) failed: \(failure)") }
        finishFirstOperation(
            failure.map { .failure(BluetoothError.operationFailed(reason: $0)) } ?? .success(value))
        startOperations()
        return true
    }

    private func finishFirstOperation(_ result: Result<[UInt8], any Error>) {
        let operation = operations.removeFirst()
        operation.timer?.cancel()
        operation.continuation?.resume(with: result)
    }

    private func cancelOperation(_ id: Int) {
        guard let index = operations.firstIndex(where: { $0.id == id }) else { return }
        let operation = operations[index]
        if !operation.isStarted {
            operation.timer?.cancel()
            operations.remove(at: index)
        }
        operation.continuation?.resume(throwing: CancellationError())
        operation.continuation = nil
        startOperations()
    }

    private func operationExpired(_ id: Int) {
        guard let link, operations.contains(where: { $0.id == id }) else { return }
        log("an operation did not end in time")
        close(link, link.isOpen ? BluetoothError.operationTimedOut : .busy)
    }

    private func newID() -> Int {
        lastID += 1
        return lastID
    }
}
