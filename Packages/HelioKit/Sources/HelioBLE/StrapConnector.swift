import HelioProtocol

/// Keeps an authenticated session with the strap: connects, and connects again with growing pauses.
public struct StrapConnector: Sendable {
    /// Pauses between attempts: 2 s like Zepp, then twice as long each time, up to 5 minutes.
    public struct RetryPolicy: Sendable {
        public var firstPause: Duration = .seconds(2)
        public var longestPause: Duration = .seconds(300)
        /// A connection that lasted this long counts as good, and the pauses start from the beginning.
        public var stableAfter: Duration = .seconds(60)
        /// After this many failures in a row `run` throws the last error; nil means it never gives up.
        public var maximumFailures: Int?

        public init() {}

        /// For an app that is mostly suspended. iOS lets it run only some 10 s after the link broke, and a new
        /// connection has to be pending by then, so the pauses stay short. Only after many failures in a row,
        /// which being out of range does not cause, they grow as usual.
        public static var background: RetryPolicy {
            var policy = RetryPolicy()
            policy.shortPauses = 10
            return policy
        }

        /// This many first pauses are at most `longestShortPause`.
        var shortPauses = 0
        var longestShortPause: Duration = .seconds(8)

        /// `failures` in a row, at least 1.
        func pause(after failures: Int) -> Duration {
            var pause = firstPause
            for _ in 1..<max(failures, 1) where pause < longestPause { pause *= 2 }
            return min(pause, failures <= shortPauses ? longestShortPause : longestPause)
        }
    }

    private let transport: BluetoothTransport
    private let authKey: AuthKey
    private let policy: RetryPolicy
    private let sessionTimeouts: StrapSession.Timeouts
    private let clock: any Clock<Duration>
    private let log: @Sendable (String) -> Void

    public init(
        transport: BluetoothTransport, authKey: AuthKey, policy: RetryPolicy = RetryPolicy(),
        sessionTimeouts: StrapSession.Timeouts = StrapSession.Timeouts(),
        clock: any Clock<Duration> = ContinuousClock(), log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.transport = transport
        self.authKey = authKey
        self.policy = policy
        self.sessionTimeouts = sessionTimeouts
        self.clock = clock
        self.log = log
    }

    /// Runs `work` with a connected session. When the link breaks, `work` is cancelled and started again with
    /// the next session. Returns when `work` does; the strap is disconnected then.
    ///
    /// Throws errors that trying again cannot fix, such as a wrong key or no permission, and `work`'s own
    /// errors. Otherwise it tries until its task is cancelled or `RetryPolicy.maximumFailures` is reached.
    public func run(_ work: @escaping @Sendable (StrapSession) async throws -> Void) async throws {
        var failures = 0
        while true {
            try Task.checkCancellation()
            let session = StrapSession(
                transport: transport, authKey: authKey, timeouts: sessionTimeouts, clock: clock, log: log)
            do {
                try await session.connect()
                await transport.rememberStrap()
            } catch let error where Self.isWorthRetrying(error) {
                failures += 1
                try await pause(after: error, failures: failures)
                continue
            }

            var result: Result<Void, any Error> = .success(())
            let lasted = await clock.measure { result = await Self.run(work, with: session) }
            await session.disconnect()
            guard case .failure(let error) = result else { return }
            guard Self.isLinkFailure(error) else { throw error }
            failures = lasted >= policy.stableAfter ? 1 : failures + 1
            try await pause(after: error, failures: failures)
        }
    }

    private static func run(
        _ work: @escaping @Sendable (StrapSession) async throws -> Void, with session: StrapSession
    ) async -> Result<Void, any Error> {
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await work(session) }
                // Ends the work also when it is not talking to the strap at the moment.
                group.addTask { try await session.waitUntilClosed() }
                defer { group.cancelAll() }
                try await group.next()
            }
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func pause(after error: any Error, failures: Int) async throws {
        if let limit = policy.maximumFailures, failures >= limit { throw error }
        if await transport.status == .bluetoothOff {
            log("waiting until Bluetooth is on")
            for await status in await transport.statuses() where status != .bluetoothOff { break }
            return
        }
        let pause = policy.pause(after: failures)
        log("next attempt in \(pause.components.seconds) s, after: \(error)")
        try await clock.sleep(for: pause)
    }

    static func isWorthRetrying(_ error: any Error) -> Bool {
        switch error {
        case StrapError.connectionLost, StrapError.timeout: true
        case BluetoothError.bluetoothOff, BluetoothError.notFound, BluetoothError.busy,
            BluetoothError.operationTimedOut, BluetoothError.operationFailed:
            true
        default: false
        }
    }

    /// While `work` runs only a broken link is a reason to start over; a request without a reply is `work`'s
    /// business.
    private static func isLinkFailure(_ error: any Error) -> Bool {
        switch error {
        case StrapError.connectionLost, BluetoothError.bluetoothOff, BluetoothError.operationTimedOut: true
        default: false
        }
    }
}
