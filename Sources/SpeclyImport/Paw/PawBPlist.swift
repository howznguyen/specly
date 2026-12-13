/// Minimal, dependency-free reader for Apple binary property lists (`bplist00`) and `NSKeyedArchiver` graphs.
///
/// Written in pure Swift (no `PropertyListSerialization`, no `NSKeyedUnarchiver`) so the exact same code runs on
/// macOS and Linux and preserves `NSKeyedArchiver` UIDs. Every index, length and offset is bounds-checked and
/// overflow-checked so corrupt inputs throw ``PawBinaryError`` instead of trapping.
public indirect enum PawPValue: Equatable, Sendable, CustomStringConvertible {
    case null
    case bool(Bool)
    case int(Int64)
    case real(Double)
    case date(Double)
    case data([UInt8])
    case string(String)
    case uid(Int)
    case array([PawPValue])
    case dict([String: PawPValue])

    public var description: String {
        switch self {
        case .null: "null"
        case .bool(let b): "\(b)"
        case .int(let i): "\(i)"
        case .real(let d): "\(d)"
        case .date(let d): "date(\(d))"
        case .data(let d): "data(\(d.count))"
        case .string(let s): s.debugDescription
        case .uid(let u): "uid(\(u))"
        case .array(let a): "[\(a.map(\.description).joined(separator: ", "))]"
        case .dict(let d): "{\(d.keys.sorted().map { "\($0): \(d[$0] ?? .null)" }.joined(separator: ", "))}"
        }
    }

    public var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var int: Int64? {
        switch self {
        case .int(let i): i
        case .bool(let b): b ? 1 : 0
        case .real(let d): d.isFinite ? Int64(exactly: d.rounded(.towardZero)) : nil
        default: nil
        }
    }

    public var bool: Bool? {
        switch self {
        case .bool(let b): b
        case .int(let i): i != 0
        default: nil
        }
    }

    public var uid: Int? {
        if case .uid(let u) = self { return u }
        return nil
    }

    public var array: [PawPValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var dict: [String: PawPValue]? {
        if case .dict(let d) = self { return d }
        return nil
    }

    public subscript(_ key: String) -> PawPValue? { dict?[key] }
}

enum PawBinaryError: Error, Equatable, Sendable, CustomStringConvertible {
    case badMagic
    case truncated
    case invalidHeader(String)
    case badObject(Int)
    case nestingTooDeep
    case invalidArchive(String)

    var description: String {
        switch self {
        case .badMagic: "invalid binary property list header (expected 'bplist00')"
        case .truncated: "binary property list is truncated"
        case .invalidHeader(let reason): "invalid binary property list trailer: \(reason)"
        case .badObject(let idx): "invalid object at index \(idx) in binary property list"
        case .nestingTooDeep: "binary property list exceeds maximum nesting depth"
        case .invalidArchive(let reason): "invalid NSKeyedArchiver payload: \(reason)"
        }
    }
}

struct PawBPlist: Sendable {
    private static let magic: [UInt8] = Array("bplist00".utf8)
    private static let maxDepth = 512

    let bytes: [UInt8]
    let offsetSize: Int
    let refSize: Int
    let numObjects: Int
    let topObject: Int
    let offsetTableOffset: Int

    static func parse(_ bytes: [UInt8]) throws -> PawPValue {
        let parser = try PawBPlist(bytes)
        return try parser.object(parser.topObject, depth: 0)
    }

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        guard bytes.count >= 40 else { throw PawBinaryError.truncated }
        guard Array(bytes[0..<8]) == Self.magic else { throw PawBinaryError.badMagic }

        let trailer = bytes.count - 32
        offsetSize = Int(bytes[trailer + 6])
        refSize = Int(bytes[trailer + 7])
        guard (1...8).contains(offsetSize) else {
            throw PawBinaryError.invalidHeader("offset size \(offsetSize) out of range 1...8")
        }
        guard (1...8).contains(refSize) else {
            throw PawBinaryError.invalidHeader("reference size \(refSize) out of range 1...8")
        }

        let rawNumObjects = try Self.readBE(bytes, at: trailer + 8, length: 8)
        let rawTopObject = try Self.readBE(bytes, at: trailer + 16, length: 8)
        let rawOffsetTable = try Self.readBE(bytes, at: trailer + 24, length: 8)

        guard let nObj = Int(exactly: rawNumObjects), nObj > 0 else {
            throw PawBinaryError.invalidHeader("object count is zero or overflows")
        }
        guard let top = Int(exactly: rawTopObject), top >= 0, top < nObj else {
            throw PawBinaryError.invalidHeader("top object index out of range")
        }
        guard let tableOff = Int(exactly: rawOffsetTable), tableOff >= 8, tableOff <= trailer else {
            throw PawBinaryError.invalidHeader("offset table starts out of bounds")
        }
        let (tableBytes, mulOverflow) = nObj.multipliedReportingOverflow(by: offsetSize)
        guard !mulOverflow else {
            throw PawBinaryError.invalidHeader("offset table size overflows")
        }
        let (tableEnd, addOverflow) = tableOff.addingReportingOverflow(tableBytes)
        guard !addOverflow, tableEnd <= trailer else {
            throw PawBinaryError.truncated
        }

        self.numObjects = nObj
        self.topObject = top
        self.offsetTableOffset = tableOff
    }

    static func readBE(_ bytes: [UInt8], at offset: Int, length: Int) throws -> UInt64 {
        guard offset >= 0, length >= 0, length <= 8 else { throw PawBinaryError.truncated }
        let (end, overflow) = offset.addingReportingOverflow(length)
        guard !overflow, end <= bytes.count else { throw PawBinaryError.truncated }
        var value: UInt64 = 0
        for i in 0..<length {
            value = (value << 8) | UInt64(bytes[offset + i])
        }
        return value
    }

    private func offset(of index: Int) throws -> Int {
        guard index >= 0, index < numObjects else { throw PawBinaryError.badObject(index) }
        let (entryOffset, mulOverflow) = index.multipliedReportingOverflow(by: offsetSize)
        guard !mulOverflow else { throw PawBinaryError.badObject(index) }
        let (pos, addOverflow) = offsetTableOffset.addingReportingOverflow(entryOffset)
        guard !addOverflow else { throw PawBinaryError.badObject(index) }
        let raw = try Self.readBE(bytes, at: pos, length: offsetSize)
        guard let off = Int(exactly: raw), off >= 8, off < offsetTableOffset else {
            throw PawBinaryError.badObject(index)
        }
        return off
    }

    private func lengthAndStart(at o: Int, low: Int, objectIndex: Int) throws -> (length: Int, start: Int) {
        if low != 0xF {
            let (start, overflow) = o.addingReportingOverflow(1)
            guard !overflow, start <= offsetTableOffset else { throw PawBinaryError.truncated }
            return (low, start)
        }
        guard o + 1 < offsetTableOffset else { throw PawBinaryError.truncated }
        let marker = bytes[o + 1]
        guard marker >> 4 == 0x1 else { throw PawBinaryError.badObject(objectIndex) }
        let exp = Int(marker & 0xF)
        guard exp <= 3 else { throw PawBinaryError.badObject(objectIndex) }
        let n = 1 << exp
        let raw = try Self.readBE(bytes, at: o + 2, length: n)
        guard let length = Int(exactly: raw), length >= 0 else {
            throw PawBinaryError.badObject(objectIndex)
        }
        let (start, overflow) = (o + 2).addingReportingOverflow(n)
        guard !overflow, start <= offsetTableOffset else { throw PawBinaryError.truncated }
        return (length, start)
    }

    private func object(_ idx: Int, depth: Int) throws -> PawPValue {
        guard depth < Self.maxDepth else { throw PawBinaryError.nestingTooDeep }
        let o = try offset(of: idx)
        let marker = bytes[o]
        let hi = Int(marker >> 4)
        let low = Int(marker & 0xF)

        switch hi {
        case 0x0:
            switch low {
            case 0x0, 0xF: return .null
            case 0x8: return .bool(false)
            case 0x9: return .bool(true)
            default: throw PawBinaryError.badObject(idx)
            }

        case 0x1:
            if low == 4 {
                // 16-byte signed integer per bplist spec; take the low 8 bytes when in Int64 range.
                let hi64 = try Self.readBE(bytes, at: o + 1, length: 8)
                let lo64 = try Self.readBE(bytes, at: o + 9, length: 8)
                let isNeg = (hi64 & (1 << 63)) != 0
                if (!isNeg && hi64 == 0 && lo64 <= UInt64(Int64.max))
                    || (isNeg && hi64 == UInt64.max && lo64 >= UInt64(bitPattern: Int64.min)) {
                    return .int(Int64(bitPattern: lo64))
                }
                throw PawBinaryError.badObject(idx)
            }
            guard low <= 3 else { throw PawBinaryError.badObject(idx) }
            let n = 1 << low
            let raw = try Self.readBE(bytes, at: o + 1, length: n)
            return .int(n == 8 ? Int64(bitPattern: raw) : Int64(raw))

        case 0x2:
            guard low == 2 || low == 3 else { throw PawBinaryError.badObject(idx) }
            let n = 1 << low
            let raw = try Self.readBE(bytes, at: o + 1, length: n)
            return .real(n == 4 ? Double(Float(bitPattern: UInt32(truncatingIfNeeded: raw))) : Double(bitPattern: raw))

        case 0x3:
            guard low == 3 else { throw PawBinaryError.badObject(idx) }
            let raw = try Self.readBE(bytes, at: o + 1, length: 8)
            return .date(Double(bitPattern: raw))

        case 0x4:
            let (n, start) = try lengthAndStart(at: o, low: low, objectIndex: idx)
            let (end, overflow) = start.addingReportingOverflow(n)
            guard !overflow, end <= offsetTableOffset else { throw PawBinaryError.truncated }
            return .data(Array(bytes[start..<end]))

        case 0x5:
            let (n, start) = try lengthAndStart(at: o, low: low, objectIndex: idx)
            let (end, overflow) = start.addingReportingOverflow(n)
            guard !overflow, end <= offsetTableOffset else { throw PawBinaryError.truncated }
            return .string(String(decoding: bytes[start..<end], as: UTF8.self))

        case 0x6:
            let (n, start) = try lengthAndStart(at: o, low: low, objectIndex: idx)
            let (byteCount, mulOverflow) = n.multipliedReportingOverflow(by: 2)
            guard !mulOverflow else { throw PawBinaryError.truncated }
            let (end, addOverflow) = start.addingReportingOverflow(byteCount)
            guard !addOverflow, end <= offsetTableOffset else { throw PawBinaryError.truncated }
            var units: [UInt16] = []
            units.reserveCapacity(n)
            for i in 0..<n {
                let hiByte = UInt16(bytes[start + 2 * i])
                let loByte = UInt16(bytes[start + 2 * i + 1])
                units.append((hiByte << 8) | loByte)
            }
            return .string(String(decoding: units, as: UTF16.self))

        case 0x8:
            let n = low + 1
            guard n <= 8 else { throw PawBinaryError.badObject(idx) }
            let raw = try Self.readBE(bytes, at: o + 1, length: n)
            guard let uid = Int(exactly: raw) else { throw PawBinaryError.badObject(idx) }
            return .uid(uid)

        case 0xA, 0xC:
            let (n, start) = try lengthAndStart(at: o, low: low, objectIndex: idx)
            let (byteCount, mulOverflow) = n.multipliedReportingOverflow(by: refSize)
            guard !mulOverflow else { throw PawBinaryError.truncated }
            let (end, addOverflow) = start.addingReportingOverflow(byteCount)
            guard !addOverflow, end <= offsetTableOffset else { throw PawBinaryError.truncated }
            var out: [PawPValue] = []
            out.reserveCapacity(n)
            for i in 0..<n {
                let refRaw = try Self.readBE(bytes, at: start + i * refSize, length: refSize)
                guard let ref = Int(exactly: refRaw) else { throw PawBinaryError.badObject(idx) }
                out.append(try object(ref, depth: depth + 1))
            }
            return .array(out)

        case 0xD:
            let (n, start) = try lengthAndStart(at: o, low: low, objectIndex: idx)
            let (halfBytes, mul1) = n.multipliedReportingOverflow(by: refSize)
            let (totalBytes, mul2) = halfBytes.multipliedReportingOverflow(by: 2)
            guard !mul1, !mul2 else { throw PawBinaryError.truncated }
            let (end, addOverflow) = start.addingReportingOverflow(totalBytes)
            guard !addOverflow, end <= offsetTableOffset else { throw PawBinaryError.truncated }
            var dict: [String: PawPValue] = [:]
            dict.reserveCapacity(n)
            for i in 0..<n {
                let kRaw = try Self.readBE(bytes, at: start + i * refSize, length: refSize)
                let vRaw = try Self.readBE(bytes, at: start + halfBytes + i * refSize, length: refSize)
                guard let kRef = Int(exactly: kRaw), let vRef = Int(exactly: vRaw) else {
                    throw PawBinaryError.badObject(idx)
                }
                let k = try object(kRef, depth: depth + 1)
                let v = try object(vRef, depth: depth + 1)
                dict[k.string ?? k.description] = v
            }
            return .dict(dict)

        default:
            throw PawBinaryError.badObject(idx)
        }
    }
}

/// Resolves an `NSKeyedArchiver` graph (`$objects` + UIDs) into plain ``PawPValue``s.
struct PawKeyedArchive: Sendable {
    private static let maxDepth = 256

    let objects: [PawPValue]
    let top: [String: PawPValue]

    init(_ root: PawPValue) throws {
        guard let objs = root["$objects"]?.array, let top = root["$top"]?.dict else {
            throw PawBinaryError.invalidArchive("missing '$objects' or '$top'")
        }
        self.objects = objs
        self.top = top
    }

    func object(at uid: Int) -> PawPValue? {
        guard uid >= 0, uid < objects.count else { return nil }
        return objects[uid]
    }

    func className(of v: PawPValue) -> String? {
        guard let c = v["$class"]?.uid, let clsObj = object(at: c) else { return nil }
        return clsObj["$classname"]?.string
    }

    /// Decodes a UID or archived container into plain values while keeping dictionary values lazy (as UIDs when archived).
    func decode(_ v: PawPValue, depth: Int = 0) -> PawPValue {
        guard depth < Self.maxDepth else { return .null }
        switch v {
        case .uid(let u):
            guard let target = object(at: u) else { return .null }
            return decode(target, depth: depth + 1)
        case .string(let s) where s == "$null":
            return .null
        case .dict(let d):
            let cls = className(of: v)
            if let s = d["NS.string"] { return decode(s, depth: depth + 1) }
            if cls == "NSNull" { return .null }
            if let keys = d["NS.keys"]?.array, let vals = d["NS.objects"]?.array {
                var out: [String: PawPValue] = [:]
                for (k, val) in zip(keys, vals) {
                    let kk = decode(k, depth: depth + 1)
                    if let uid = val.uid {
                        out[kk.string ?? kk.description] = .uid(uid)
                    } else {
                        out[kk.string ?? kk.description] = val
                    }
                }
                return .dict(out)
            }
            if let vals = d["NS.objects"]?.array {
                return .array(vals.map { decode($0, depth: depth + 1) })
            }
            if let bytes = d["NS.bytes"] ?? d["NS.data"] { return bytes }
            return v
        default:
            return v
        }
    }
}
