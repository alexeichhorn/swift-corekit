public import Hummingbird

/// A handler parameter resolved from the request, e.g. the authenticated user.
public protocol RequestResolvable: Sendable {
    static func resolve(from request: Request) async throws -> Self

    /// Documented as required by every operation that takes this parameter.
    static var openAPISecurity: OpenAPISecurityScheme? { get }
}

extension RequestResolvable {
    public static var openAPISecurity: OpenAPISecurityScheme? { nil }
}

extension HTTPFields {
    /// The token of an `Authorization: Bearer <token>` header, the scheme matched in any case. A missing header or
    /// another scheme gives `nil`, and so do repeated headers.
    public var bearerToken: String? {
        let values = self[values: .authorization]
        guard values.count == 1, let value = values.first, value.lowercased().hasPrefix("bearer ") else { return nil }
        return String(value.dropFirst("bearer ".count).drop { $0 == " " })
    }
}
