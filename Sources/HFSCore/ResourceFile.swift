import Foundation

/// A classic resource fork (Inside Macintosh: More Macintosh Toolbox, 1-121). Reads the map up front and
/// resource data on demand.
public struct ResourceFile {
    public struct Ref {
        public let type: UInt32
        public let id: Int16
        let nameOffset: UInt16
        let attributes: UInt8
        let dataOffset: UInt32
    }

    let read: (UInt64, Int) throws -> Data
    let dataOffset, dataLength: UInt32
    let map: Data
    public let refs: [Ref]

    public static func code(_ s: String) -> UInt32 {
        (s.data(using: .macOSRoman) ?? Data()).prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
    }

    public init(read: @escaping (UInt64, Int) throws -> Data, size: UInt64) throws {
        guard size >= 16 else { throw HFSError.corrupt("resource fork header") }
        let h = try read(0, 16)
        let mapOffset = h.be32(4), mapLength = h.be32(12)
        dataOffset = h.be32(0); dataLength = h.be32(8)
        guard mapLength >= 30, UInt64(mapOffset) + UInt64(mapLength) <= size,
              UInt64(dataOffset) + UInt64(dataLength) <= size else { throw HFSError.corrupt("resource fork header") }
        self.read = read
        map = try read(UInt64(mapOffset), Int(mapLength))
        let typeList = Int(map.be16(24))
        guard typeList + 2 <= map.count else { throw HFSError.corrupt("resource type list") }
        var refs: [Ref] = []
        for t in 0 ..< (Int(map.be16(typeList)) + 1) & 0xFFFF {
            let o = typeList + 2 + t * 8
            guard o + 8 <= map.count else { throw HFSError.corrupt("resource type list") }
            let list = typeList + Int(map.be16(o + 6))
            for r in 0 ... Int(map.be16(o + 4)) {
                let p = list + r * 12
                guard p + 12 <= map.count else { throw HFSError.corrupt("resource reference list") }
                refs.append(Ref(type: map.be32(o), id: Int16(bitPattern: map.be16(p)), nameOffset: map.be16(p + 2),
                                attributes: map.u8(p + 4), dataOffset: map.be32(p + 4) & 0xFFFFFF))
            }
        }
        self.refs = refs
    }

    public init(fork: Fork) throws {
        try self.init(read: { try fork.read(at: $0, count: $1) }, size: fork.logicalSize)
    }

    public init(data: Data) throws {
        try self.init(read: { o, n in data.subdata(in: data.startIndex + Int(o) ..< data.startIndex + min(data.count, Int(o) + n)) },
                      size: UInt64(data.count))
    }

    /// A fork with no resources.
    public static let empty: Data = {
        var d = Data(count: 256 + 30)
        let r = ResourceFile.self
        d.replaceSubrange(0 ..< 16, with: r.be32(256) + r.be32(256) + r.be32(0) + r.be32(30))
        d.replaceSubrange(256 ..< 272, with: d[0 ..< 16])
        d.replaceSubrange(256 + 24 ..< 256 + 30, with: r.be16(28) + r.be16(30) + r.be16(0xFFFF))
        return d
    }()

    public func contains(_ type: String, _ id: Int16) -> Bool {
        refs.contains { $0.type == Self.code(type) && $0.id == id }
    }

    public func data(_ type: String, _ id: Int16) throws -> Data? {
        guard let r = refs.first(where: { $0.type == Self.code(type) && $0.id == id }) else { return nil }
        let o = UInt64(dataOffset) + UInt64(r.dataOffset)
        let len = UInt64(try read(o, 4).be32(0))
        guard o + 4 + len <= UInt64(dataOffset) + UInt64(dataLength) else { throw HFSError.corrupt("resource data") }
        return try read(o + 4, Int(len))
    }

    /// The whole fork with one resource appended. Existing resource data stays byte-for-byte where it was.
    public func adding(_ type: String, id: Int16, data new: Data) throws -> Data {
        var out = try read(0, Int(dataOffset + dataLength))
        out += Self.be32(UInt32(new.count)) + new
        var order: [UInt32] = [], groups: [UInt32: [Ref]] = [:]
        for r in refs + [Ref(type: Self.code(type), id: id, nameOffset: 0xFFFF, attributes: 0, dataOffset: dataLength)] {
            if groups[r.type] == nil { order.append(r.type) }
            groups[r.type, default: []].append(r)
        }
        let typeListLength = 2 + order.count * 8 + (refs.count + 1) * 12
        var m = Data(count: 22) + Self.be16(map.be16(22)) + Self.be16(28) + Self.be16(UInt16(28 + typeListLength))
        m += Self.be16(UInt16(truncatingIfNeeded: order.count - 1))
        var refOffset = 2 + order.count * 8
        for t in order {
            m += Self.be32(t) + Self.be16(UInt16(groups[t]!.count - 1)) + Self.be16(UInt16(refOffset))
            refOffset += groups[t]!.count * 12
        }
        for t in order {
            for r in groups[t]! {
                m += Self.be16(UInt16(bitPattern: r.id)) + Self.be16(r.nameOffset) + Self.be32(UInt32(r.attributes) << 24 | r.dataOffset) + Self.be32(0)
            }
        }
        let names = Int(map.be16(26))
        if names < map.count { m += map[(map.startIndex + names)...] }
        let header = Self.be32(dataOffset) + Self.be32(UInt32(out.count)) + Self.be32(dataLength + 4 + UInt32(new.count)) + Self.be32(UInt32(m.count))
        out.replaceSubrange(0 ..< 16, with: header)
        m.replaceSubrange(0 ..< 16, with: header)
        return out + m
    }

    static func be16(_ v: UInt16) -> Data { Data([UInt8(v >> 8), UInt8(v & 0xFF)]) }
    static func be32(_ v: UInt32) -> Data { Data([UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)]) }
}
