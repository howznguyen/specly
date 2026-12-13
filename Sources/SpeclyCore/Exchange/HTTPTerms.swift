// Small HTTP vocabulary shared by SpeclyHTTP, SpeclyOpenAPI and the app.

/// The HTTP methods an OpenAPI path item can hold, in path item order (that order is what `<` sorts by).
/// Core requests keep their method as text (`Request.method`), since a request may use any method.
public enum HTTPMethod: String, Sendable, Codable, Equatable, CaseIterable, Comparable {
    case get, put, post, delete, options, head, patch, trace

    public static func < (lhs: HTTPMethod, rhs: HTTPMethod) -> Bool {
        allCases.firstIndex(of: lhs) ?? 0 < allCases.firstIndex(of: rhs) ?? 0
    }
}

/// Where a request parameter goes.
public enum ParameterLocation: String, Sendable, Codable, Equatable {
    case query, path, header, cookie
}
