/// Runs `operation` and gives up with `error` after `duration`; nil means never. The operation is cancelled then and has to
/// react to it. Cancelling the caller ends in `CancellationError`, never in `error`.
package func withTimeout<Value: Sendable>(
    _ duration: Duration?, clock: any Clock<Duration>, error: StrapError,
    operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    guard let duration else { return try await operation() }
    return try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await clock.sleep(for: duration)
            throw error
        }
        defer { group.cancelAll() }
        guard let value = try await group.next() else { throw CancellationError() }
        return value
    }
}
