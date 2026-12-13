// SpeclyCore: domain model, YAML collection format, environments and platform protocols.
// Rule: no other Specly target, no AppKit/SwiftUI/CloudKit. See ARCHITECTURE.md.

/// The version of the on-disk collection format (`format:` in collection.yaml).
public enum CollectionFormat {
    public static let current = 1
}
