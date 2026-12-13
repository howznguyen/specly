import Foundation
import Observation
import SpeclyCore

/// In-memory cache of introspected GraphQL schemas keyed by endpoint URL.
@MainActor
@Observable
final class GraphQLSchemaCache {
    static let shared = GraphQLSchemaCache()

    struct Entry: Equatable {
        let schema: GraphQLSchema
        let fetchedAt: Date
    }

    private(set) var entries: [String: Entry] = [:]
    private(set) var loadingEndpoints: Set<String> = []
    private(set) var errors: [String: String] = [:]

    func entry(for endpoint: String) -> Entry? {
        entries[normalize(endpoint)]
    }

    func isLoading(for endpoint: String) -> Bool {
        loadingEndpoints.contains(normalize(endpoint))
    }

    func error(for endpoint: String) -> String? {
        errors[normalize(endpoint)]
    }

    func fetch(model: AppModel, draft: RequestDraft) {
        let key = normalize(model.graphqlEndpointURL(for: draft))
        guard !loadingEndpoints.contains(key) else { return }
        loadingEndpoints.insert(key)
        errors[key] = nil

        Task { @MainActor in
            defer { loadingEndpoints.remove(key) }
            do {
                let (resolvedEndpoint, schema) = try await model.sendGraphQLIntrospection(for: draft)
                let entry = Entry(schema: schema, fetchedAt: Date())
                entries[key] = entry
                let resolvedKey = normalize(resolvedEndpoint)
                if resolvedKey != key {
                    entries[resolvedKey] = entry
                }
                errors[key] = nil
                errors[resolvedKey] = nil
            } catch {
                errors[key] = error.localizedDescription
            }
        }
    }

    private func normalize(_ url: String) -> String {
        url.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
