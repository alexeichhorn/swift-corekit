import CoreKit
import Foundation
import Hummingbird
import HummingbirdTesting
import Testing

@testable import CoreKitHummingbird

/// Answers what it was given, one string per parameter.
@GET(orderRouter, "/search")
func searchOrders(status: String?, pageSize: Int = 10, ids: [UUID] = [], minTotal: Double) async throws -> [String] {
    [status ?? "none", String(pageSize), ids.map(\.uuidString).joined(separator: " "), String(minTotal)]
}

@Test func simpleTypesBindAsQueryParameters() async throws {
    let router = Router()
    try OpenAPIDocument(title: "Test", version: "1.0.0", routers: testRouters).register(on: router)

    try await Application(router: router).test(.router) { client in
        func search(_ query: String) async throws -> (status: HTTPResponse.Status, body: String) {
            let response = try await client.execute(uri: "/orders/search?\(query)", method: .get)
            return (response.status, String(buffer: response.body))
        }

        // An absent optional is `nil`, and an absent parameter with a default takes it.
        #expect(try await search("min_total=9.5").body == #"["none","10","","9.5"]"#)
        // Values are decoded as form values are, and a list reads a repeated key, commas, or both.
        let (first, second, third) = (UUID(), UUID(), UUID())
        #expect(
            try await search("status=gift+wrap%21&page_size=2&ids=\(first)&ids=\(second),\(third)&min_total=1").body
                == #"["gift wrap!","2","\#(first) \#(second) \#(third)","1.0"]"#)

        #expect(try await search("status=open").status == .badRequest, "a required parameter is missing")
        #expect(try await search("min_total=cheap").status == .badRequest)
        #expect(try await search("min_total=1&ids=\(first),nope").status == .badRequest)
        #expect(try await search("min_total=1&min_total=2").status == .badRequest, "a single value is given twice")

        let document = try #require(
            try JSONSerialization.jsonObject(
                with: Data(try await client.execute(uri: "/openapi.json", method: .get).body.readableBytesView))
                as? [String: Any])
        let paths = try #require(document["paths"] as? [String: [String: [String: Any]]])
        #expect(
            paths["/orders/search"]?["get"]?["parameters"] as? [NSDictionary] == [
                ["name": "status", "in": "query", "required": false, "schema": ["type": "string"]],
                [
                    "name": "page_size", "in": "query", "required": false,
                    "schema": ["type": "integer", "format": "int64", "default": 10],
                ],
                [
                    "name": "ids", "in": "query", "required": false,
                    "schema": ["type": "array", "items": ["type": "string", "format": "uuid"], "default": [String]()],
                ],
                ["name": "min_total", "in": "query", "required": true, "schema": ["type": "number", "format": "double"]],
            ]
        )
    }
}

@GET(orderRouter, "/page")
func pageOrders(page: UInt8, discount: Float?, ids: Array<Int32> = []) async throws -> [String] {
    [String(page), discount.map { String($0) } ?? "none", ids.map { String($0) }.joined(separator: " ")]
}

/// Every integer type, `Float` and the `Array<T>` spelling are query parameters too.
@Test func queryParametersTakeTheOtherNumberTypes() async throws {
    let router = Router()
    try OpenAPIDocument(title: "Test", version: "1.0.0", routers: testRouters).register(on: router)

    try await Application(router: router).test(.router) { client in
        let page = try await client.execute(uri: "/orders/page?page=3&discount=0.5&ids=1,2", method: .get)
        #expect(String(buffer: page.body) == #"["3","0.5","1 2"]"#)
        #expect(try await client.execute(uri: "/orders/page?page=300", method: .get).status == .badRequest, "beyond a UInt8")
    }
}

@GET(orderRouter, "/affordable")
func affordableOrders(maxTotal: Double = .infinity) async throws -> [String] { [String(maxTotal)] }

/// JSON has no infinity, so the document leaves such a default out.
@Test func aNonFiniteDefaultStaysOutOfTheDocument() async throws {
    let router = Router()
    try OpenAPIDocument(title: "Test", version: "1.0.0", routers: testRouters).register(on: router)

    try await Application(router: router).test(.router) { client in
        let document = try #require(
            try JSONSerialization.jsonObject(
                with: Data(try await client.execute(uri: "/openapi.json", method: .get).body.readableBytesView))
                as? [String: Any])
        let paths = try #require(document["paths"] as? [String: [String: [String: Any]]])
        #expect(
            paths["/orders/affordable"]?["get"]?["parameters"] as? [NSDictionary] == [
                ["name": "max_total", "in": "query", "required": false, "schema": ["type": "number", "format": "double"]]
            ])
    }
}

/// Both would read the same value, and OpenAPI lists a query parameter once. Built by hand: a handler like this would
/// fail every document of the test binary.
@Test func aQueryKeyBoundTwiceIsRejected() {
    let endpoint = Endpoint(
        method: .get, path: "/", operationID: "list_orders", summary: nil, pathParameters: [], query: ListOrdersQuery.self,
        queryParameters: [.init("limit", Int.self)], body: nil, security: [], response: .noContent
    ) { _, _ in Response(status: .noContent) }
    #expect(throws: (any Error).self) { try endpoint.queryProperties() }
}

@GET(orderRouter, "/recent")
func recentOrders(query: ListOrdersQuery, ids: [Int64] = []) async throws -> [String] { ids.map { String($0) } }

/// The `query` struct's decoder rejects a repeated key, so the document tells clients to send the list with commas.
@Test func aListNextToAQueryStructIsDocumentedWithCommas() async throws {
    let router = Router()
    try OpenAPIDocument(title: "Test", version: "1.0.0", routers: testRouters).register(on: router)

    try await Application(router: router).test(.router) { client in
        #expect(String(buffer: try await client.execute(uri: "/orders/recent?limit=1&ids=7,8", method: .get).body) == #"["7","8"]"#)

        let document = try #require(
            try JSONSerialization.jsonObject(
                with: Data(try await client.execute(uri: "/openapi.json", method: .get).body.readableBytesView))
                as? [String: Any])
        let paths = try #require(document["paths"] as? [String: [String: [String: Any]]])
        let parameters = try #require(paths["/orders/recent"]?["get"]?["parameters"] as? [NSDictionary])
        #expect(
            parameters.last == [
                "name": "ids", "in": "query", "required": false, "explode": false,
                "schema": ["type": "array", "items": ["type": "integer", "format": "int64"], "default": [Int]()],
            ])
    }
}

@GET(orderRouter, "/filtered")
func filteredOrders(`where`: String) async throws -> [String] { [`where`] }

/// The backticks of an escaped name aren't part of its key.
@Test func anEscapedParameterNameBindsWithoutItsBackticks() async throws {
    let router = Router()
    try OpenAPIDocument(title: "Test", version: "1.0.0", routers: testRouters).register(on: router)

    try await Application(router: router).test(.router) { client in
        let filtered = try await client.execute(uri: "/orders/filtered?where=open", method: .get)
        #expect(String(buffer: filtered.body) == #"["open"]"#)
    }
}
