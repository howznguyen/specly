import SpeclyCore

// These types moved to SpeclyCore so SpeclyHTTP, SpeclyOpenAPI and the app share one definition.
// The aliases keep `import SpeclyOpenAPI` alone (and names like `SpeclyOpenAPI.HTTPMethod`) compiling.

public typealias JSONNode = SpeclyCore.JSONNode
public typealias JSONObject = SpeclyCore.JSONObject
public typealias DocumentReadError = SpeclyCore.DocumentReadError
public typealias Pointer = SpeclyCore.Pointer
public typealias HTTPMethod = SpeclyCore.HTTPMethod
public typealias ParameterLocation = SpeclyCore.ParameterLocation
public typealias FetchRequest = SpeclyCore.FetchRequest
public typealias FetchResponse = SpeclyCore.FetchResponse
public typealias SpecFetcher = SpeclyCore.SpecFetcher
public typealias HTTPHeader = SpeclyCore.HTTPHeader
