import CoreKit
import Testing

private struct OutOfStock: Error, CustomStringConvertible {
    let description = "out of stock"
}

private enum PaymentError: Error {
    case declined(code: Int)
}

private struct Warehouse {
    static let countLine = #line + 1
    func count() throws -> Int { throw OutOfStock() }

    func reserve() async throws {
        await Task.yield()
        throw OutOfStock()
    }

    /// Fails with an error that another task hands to a continuation.
    func restock() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            Task.detached { continuation.resume(throwing: OutOfStock()) }
        }
    }
}

private struct OrderService {
    let warehouse = Warehouse()

    func stock() throws -> Int { try warehouse.count() }
    func pack() async throws { try await warehouse.reserve() }
    func submit() async throws { try await pack() }
    func ship() async throws { try await warehouse.reserve() }
    func pay() throws { throw PaymentError.declined(code: 51) }

    func resubmit() async throws {
        do { try await pack() } catch { throw error }
    }

    /// Throws its own error after a hundred that were caught and freed, so it likely gets the memory of one of them.
    func audit() throws {
        for _ in 0..<100 { _ = try? warehouse.count() }
        throw OutOfStock()
    }
}

/// The error `operation` throws, as it was thrown. A trace belongs to that one thrown instance: a cast to the
/// concrete type, as `#expect(throws:)` does, copies the error and leaves the trace behind.
///
/// `operation` runs in a task of its own, where the trace begins. Below a test are the frames of the test runner,
/// which take seconds to symbolicate.
private func thrownError(_ operation: @escaping @Sendable () async throws -> Void) async -> any Error {
    struct NothingThrown: Error {}
    return await Task {
        do { try await operation() } catch { return error }
        return NothingThrown()
    }.value
}

/// `errorDescription` without the line numbers, which move with every edit of this file.
private func describe(_ error: any Error) -> String {
    errorDescription(error).replacing(/:\d+\)/, with: ")")
}

private let file = "(ErrorTraceTests.swift)"

/// Traces come from the `Runtime` module's backtraces, which macOS has from version 26.
private var tracesErrors: Bool {
    if #available(macOS 26, *) { true } else { false }
}

/// Every trace ends in the functions of this file. The frames before them are the test's own.
@Suite(.enabled(if: tracesErrors)) struct ErrorTraceTests {
    init() {
        ErrorTrace.install()
    }

    @Test func asyncThrowsAreTracedThroughTheirCallers() async {
        let error = await thrownError { try await OrderService().submit() }
        #expect(
            describe(error).hasSuffix(
                "OrderService.submit \(file) -> OrderService.pack \(file) -> Warehouse.reserve \(file): out of stock"))
    }

    @Test func syncThrowsAreTracedWithTheLineOfTheThrow() async {
        let error = await thrownError { _ = try OrderService().stock() }
        #expect(describe(error).hasSuffix("OrderService.stock \(file) -> Warehouse.count \(file): out of stock"))
        #expect(errorDescription(error).hasSuffix("Warehouse.count (ErrorTraceTests.swift:\(Warehouse.countLine)): out of stock"))
    }

    @Test func rethrownErrorsKeepTheTraceOfTheirFirstThrow() async {
        let error = await thrownError { try await OrderService().resubmit() }
        #expect(
            describe(error).hasSuffix(
                "OrderService.resubmit \(file) -> OrderService.pack \(file) -> Warehouse.reserve \(file): out of stock"))
    }

    @Test func newErrorsNeverTakeTheTraceOfFreedOnes() async {
        let error = await thrownError { try OrderService().audit() }
        #expect(describe(error).hasSuffix("OrderService.audit \(file): out of stock"))
    }

    /// Cancellation is thrown often and is no failure, so it costs no backtrace.
    @Test func cancellationHasNoTrace() async {
        let error = await thrownError { throw CancellationError() }
        #expect(errorDescription(error) == String(reflecting: CancellationError()))
    }

    @Test func parallelTasksKeepTheirOwnTraces() async {
        let descriptions = await withTaskGroup(of: (ships: Bool, description: String).self) { group in
            for number in 0..<50 {
                group.addTask {
                    let ships = number.isMultiple(of: 2)
                    let error = await thrownError {
                        if ships { try await OrderService().ship() } else { try await OrderService().submit() }
                    }
                    return (ships, describe(error))
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        for (ships, description) in descriptions {
            let caller = ships ? "OrderService.ship" : "OrderService.submit \(file) -> OrderService.pack"
            #expect(description.hasSuffix("\(caller) \(file) -> Warehouse.reserve \(file): out of stock"))
        }
    }

    /// The trace is kept beside the error, which stays what was thrown.
    @Test func tracedErrorsStillMatchTypedCatches() {
        do {
            try OrderService().pay()
        } catch PaymentError.declined(let code) {
            #expect(code == 51)
        } catch {
            Issue.record("caught \(error) as an untyped error")
        }
    }

    @Test func errorsResumedThroughAContinuationAreTracedFromTheAwait() async {
        let error = await thrownError { try await Warehouse().restock() }
        #expect(describe(error).hasSuffix("Warehouse.restock \(file): out of stock"))
    }

    /// The trace of the first throw leads the whole chain, and no wrapper adds its own.
    @Test func contextErrorsCarryTheTraceOfTheirCauseOnce() async {
        let error = await thrownError {
            try await withContext("failed to submit order") {
                try await withContext("failed to pack") { try await OrderService().pack() }
            }
        }
        #expect(
            describe(error).hasSuffix(
                "OrderService.pack \(file) -> Warehouse.reserve \(file): failed to submit order: failed to pack: out of stock"))
        #expect((error as? ContextError)?.description == "failed to submit order: failed to pack: out of stock")
    }
}
