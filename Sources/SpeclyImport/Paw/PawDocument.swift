import Foundation
import SpeclyCore

/// Pure-Swift reader for Paw / RapidAPI for Mac `.paw` documents (Core Data `NSBinaryStoreType`).
///
/// Layout:
/// - bytes `0..<8`: `"CoreData"` magic
/// - big-endian 8-byte header fields at `0x10` (metadata offset), `0x18` (metadata length),
///   `0x20` (data offset), `0x28` (data length)
/// - metadata: `bplist00` `NSKeyedArchiver` dictionary (`NSStoreType = "Binary"`,
///   `NSStoreModelVersionIdentifiers = ["LMDocumentVersionN"]`)
/// - data: `bplist00` `NSKeyedArchiver` with `$top.mapData = { primaryKey: NSDictionaryMapNode }`
///
/// Runs identically on macOS and Linux without `CoreData`, `AppKit`, or `NSKeyedUnarchiver`.
public struct PawDocument: Equatable, Sendable {
    public struct Node: Equatable, Sendable {
        public let entity: String
        public let pk: Int64
        public let attrs: [String: PawPValue]
        public let rels: [String: [Int64]]

        public init(entity: String, pk: Int64, attrs: [String: PawPValue], rels: [String: [Int64]]) {
            self.entity = entity
            self.pk = pk
            self.attrs = attrs
            self.rels = rels
        }
    }

    private static let coreDataMagic: [UInt8] = Array("CoreData".utf8)
    private static let bplistMagic: [UInt8] = Array("bplist00".utf8)

    public let storeType: String?
    public let modelVersion: String?
    public let schemaVersion: Int
    public let nodes: [Int64: Node]
    /// Document UUID from `LMDocumentInfo.uuid`, when present.
    public let documentID: String?
    /// Project name from `LMDocumentInfo.projectInfo`, when present.
    public let documentName: String?

    init(storeType: String?, modelVersion: String?, schemaVersion: Int, nodes: [Int64: Node],
         documentID: String?, documentName: String?) {
        self.storeType = storeType
        self.modelVersion = modelVersion
        self.schemaVersion = schemaVersion
        self.nodes = nodes
        self.documentID = documentID
        self.documentName = documentName
    }

    public init(contentsOf url: URL) throws {
        try self.init(data: try Data(contentsOf: url))
    }

    public init(data: Data) throws {
        try self.init(bytes: Array(data))
    }

    public init(bytes b: [UInt8]) throws {
        guard b.count >= 8, Array(b[0..<8]) == Self.coreDataMagic else {
            throw ImportError(.notPaw, "not a Paw document (missing CoreData binary store header)")
        }
        guard b.count > 0x40 else {
            throw ImportError(.invalidPaw, "Paw document is truncated (header incomplete)")
        }

        let (metaRange, dataRange) = try Self.locateBlobs(in: b)

        let metaArchive: PawKeyedArchive
        do {
            let metaPlist = try PawBPlist.parse(Array(b[metaRange]))
            metaArchive = try PawKeyedArchive(metaPlist)
        } catch let error as PawBinaryError {
            throw ImportError(.invalidPaw, "could not read Paw metadata archive: \(error)")
        }

        let metaRoot = metaArchive.decode(metaArchive.top["root"] ?? .uid(1))
        let storeType = metaRoot["NSStoreType"].map { metaArchive.decode($0) }?.string
        if let storeType, storeType != "Binary" {
            throw ImportError(.notPaw, "unsupported Core Data store type '\(storeType)' (expected Binary)")
        }

        let modelVersion = metaRoot["NSStoreModelVersionIdentifiers"]
            .flatMap { metaArchive.decode($0).array?.first }
            .map { metaArchive.decode($0) }?.string

        let resolvedVersion: Int
        if let mv = modelVersion {
            guard mv.hasPrefix("LMDocument") else {
                throw ImportError(.notPaw, "this Core Data store is not a Paw document (model '\(mv)')")
            }
            let digits = mv.filter(\.isNumber)
            guard let parsed = Int(digits), PawSchemas.table[parsed] != nil else {
                let range = "\(PawSchemas.supportedVersions.lowerBound)-\(PawSchemas.supportedVersions.upperBound)"
                throw ImportError(.unsupportedVersion,
                                  "Paw document model version '\(mv)' is not supported (supported versions: \(range))")
            }
            resolvedVersion = parsed
        } else {
            resolvedVersion = PawSchemas.supportedVersions.upperBound
        }

        let dataArchive: PawKeyedArchive
        do {
            let dataPlist = try PawBPlist.parse(Array(b[dataRange]))
            dataArchive = try PawKeyedArchive(dataPlist)
        } catch let error as PawBinaryError {
            throw ImportError(.invalidPaw, "could not read Paw data archive: \(error)")
        }

        guard let mapUID = dataArchive.top["mapData"], let map = dataArchive.decode(mapUID).dict else {
            throw ImportError(.invalidPaw, "Paw data archive is missing '$top.mapData'")
        }

        var parsedNodes: [Int64: Node] = [:]
        parsedNodes.reserveCapacity(map.count)
        for (_, nodeRef) in map {
            guard let uid = nodeRef.uid, let raw = dataArchive.object(at: uid) else { continue }
            guard let entity = dataArchive.decode(raw["NSEntityName"] ?? .null).string,
                  let pk = raw["NSPrimaryKey64"]?.int else { continue }
            let values = dataArchive.decode(raw["NSAttributeValues"] ?? .null).array ?? []
            var attrs: [String: PawPValue] = [:]
            if let names = PawSchemas.attributes(for: entity, valueCount: values.count, version: resolvedVersion) {
                for (i, name) in names.enumerated() {
                    attrs[name] = dataArchive.decode(values[i])
                }
            }
            var rels: [String: [Int64]] = [:]
            if let rn = raw["NSRelatedNodes"], let rd = dataArchive.decode(rn).dict {
                for (k, v) in rd {
                    let pks = (dataArchive.decode(v).array ?? []).compactMap { dataArchive.decode($0).int }
                    rels[k] = pks
                }
            }
            parsedNodes[pk] = Node(entity: entity, pk: pk, attrs: attrs, rels: rels)
        }

        if modelVersion == nil, !parsedNodes.isEmpty,
           !parsedNodes.values.contains(where: { $0.entity.hasPrefix("LM") }) {
            throw ImportError(.notPaw, "this Core Data binary store contains no Paw entities")
        }

        self.storeType = storeType
        self.modelVersion = modelVersion
        self.schemaVersion = resolvedVersion
        self.nodes = parsedNodes

        let docInfo = parsedNodes.values.first { $0.entity == "LMDocumentInfo" }
        self.documentID = docInfo?.attrs["uuid"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        self.documentName = Self.extractProjectName(from: docInfo?.attrs["projectInfo"]?.string)
    }

    private static func locateBlobs(in b: [UInt8]) throws -> (meta: Range<Int>, data: Range<Int>) {
        func readRange(offsetAt oOff: Int, lengthAt lOff: Int) -> Range<Int>? {
            guard let rawOff = try? PawBPlist.readBE(b, at: oOff, length: 8),
                  let rawLen = try? PawBPlist.readBE(b, at: lOff, length: 8),
                  let off = Int(exactly: rawOff),
                  let len = Int(exactly: rawLen),
                  off >= 0x30, len > 0 else { return nil }
            let (end, overflow) = off.addingReportingOverflow(len)
            guard !overflow, end <= b.count else { return nil }
            return off..<end
        }

        if let meta = readRange(offsetAt: 0x10, lengthAt: 0x18),
           let data = readRange(offsetAt: 0x20, lengthAt: 0x28) {
            return (meta, data)
        }

        // Fallback: scan for embedded `bplist00` chunks (in Core Data binary stores, data precedes metadata).
        var starts: [Int] = []
        if b.count >= 8 {
            for i in 0...(b.count - 8) {
                if b[i] == Self.bplistMagic[0], Array(b[i..<(i + 8)]) == Self.bplistMagic {
                    starts.append(i)
                }
            }
        }
        guard starts.count >= 2 else {
            throw ImportError(.invalidPaw, "Paw document is truncated (missing binary property list sections)")
        }
        let dataRange = starts[0]..<starts[1]
        let metaRange = starts[1]..<b.count
        return (metaRange, dataRange)
    }

    private static func extractProjectName(from projectInfo: String?) -> String? {
        guard let projectInfo, !projectInfo.isEmpty,
              let json = try? JSONNode.parseJSON(Data(projectInfo.utf8)),
              let name = json["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return name
    }
}
