import CoreKit
import Hummingbird
import HummingbirdTesting
import Testing

private struct OutOfStock: Error, CustomStringConvertible {
    let description = "out of stock"
}

private func reserveStock() async throws {
    await Task.yield()
    throw OutOfStock()
}

/// Answers with the description of its own error, the text a log line of the failure would carry.
private func reserveOrder(request: Request, context: BasicRequestContext) async -> String {
    do { try await reserveStock() } catch { return errorDescription(error) }
    return "reserved"
}

/// Traces come from the `Runtime` module's backtraces, which macOS has from version 26.
private var tracesErrors: Bool {
    if #available(macOS 26, *) { true } else { false }
}

/// A request runs below some fifteen frames of the server and the router, which say nothing about its failure.
@Test(.enabled(if: tracesErrors)) func tracesOfRouteErrorsLeaveOutTheFramesOfDependencies() async throws {
    ErrorTrace.install()
    let router = Router()
    router.get("/orders/reserve", use: reserveOrder)

    try await Application(router: router).test(.live) { client in
        let response = try await client.execute(uri: "/orders/reserve", method: .get)
        #expect(
            String(buffer: response.body).replacing(/:\d+\)/, with: ")")
                == "reserveOrder (ErrorTraceRouteTests.swift) -> reserveStock (ErrorTraceRouteTests.swift): out of stock")
    }
}
