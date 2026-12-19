import Foundation

public struct Extent: Equatable, Sendable {
    public let start: UInt16
    public let count: UInt16
}

func extentRecord(_ d: Data, _ o: Int) -> [Extent] {
    (0 ..< 3).map { Extent(start: d.be16(o + $0 * 4), count: d.be16(o + $0 * 4 + 2)) }
}

/// Master Directory Block (Inside Macintosh: Files, 2-60).
public struct MasterDirectoryBlock: Sendable {
    public let createDate, modifyDate, backupDate: UInt32
    public let attributes: UInt16
    public let rootFileCount: UInt16
    public let bitmapStart: UInt16
    public let allocationBlockCount: UInt16
    public let allocationBlockSize: UInt32
    public let firstAllocationBlock: UInt16
    public let nextCatalogID: UInt32
    public let freeBlocks: UInt16
    public let rawName: [UInt8]
    public let fileCount, folderCount: UInt32
    public let finderInfo: [UInt8]
    public let extentsFileSize: UInt32
    public let extentsFileExtents: [Extent]
    public let catalogFileSize: UInt32
    public let catalogFileExtents: [Extent]

    init(_ d: Data) throws {
        guard d.be16(0) == ContainerScanner.hfsSig else { throw HFSError.notHFS("bad MDB signature") }
        createDate = d.be32(2); modifyDate = d.be32(6); attributes = d.be16(10)
        rootFileCount = d.be16(12); bitmapStart = d.be16(14)
        allocationBlockCount = d.be16(18); allocationBlockSize = d.be32(20)
        firstAllocationBlock = d.be16(28); nextCatalogID = d.be32(30); freeBlocks = d.be16(34)
        rawName = d.pascal(36, max: 27)
        backupDate = d.be32(64)
        fileCount = d.be32(84); folderCount = d.be32(88)
        finderInfo = d.bytes(92, 32)
        extentsFileSize = d.be32(130); extentsFileExtents = extentRecord(d, 134)
        catalogFileSize = d.be32(146); catalogFileExtents = extentRecord(d, 150)
        guard allocationBlockSize >= 512, allocationBlockSize % 512 == 0 else {
            throw HFSError.corrupt("allocation block size \(allocationBlockSize)")
        }
    }
}

public struct ForkInfo: Sendable {
    public let logicalSize: UInt32
    public let physicalSize: UInt32
    public let extents: [Extent]
}

public struct CatalogEntry: Sendable {
    public enum Kind: Sendable { case file, directory }
    public let kind: Kind
    public let parentID: UInt32
    public let id: UInt32
    /// Name as stored on disk (Mac Roman).
    public let rawName: [UInt8]
    public let createDate, modifyDate, backupDate: UInt32
    /// 32 bytes: FInfo+FXInfo (files) or DInfo+DXInfo (folders); the layout of the com.apple.FinderInfo xattr.
    public let finderInfo: [UInt8]
    public let flags: UInt16
    /// Folder item count.
    public let valence: UInt16
    public let dataFork: ForkInfo
    public let resourceFork: ForkInfo

    public var isDirectory: Bool { kind == .directory }
    public var isLocked: Bool { kind == .file && flags & 0x01 != 0 }
    /// Mac Roman decoded name.
    public var name: String { MacRoman.decode(rawName) }
    /// Name as it appears in a POSIX path: "/" is shown as ":".
    public var posixName: String { name.replacingOccurrences(of: "/", with: ":") }
    public var fileType: String { MacRoman.fourCC(Array(finderInfo[0 ..< 4])) }
    public var creator: String { MacRoman.fourCC(Array(finderInfo[4 ..< 8])) }
}

public enum MacRoman {
    public static func decode(_ b: [UInt8]) -> String { String(bytes: b, encoding: .macOSRoman) ?? "" }
    public static func fourCC(_ b: [UInt8]) -> String { decode(b) }
    /// HFS stores local time in seconds since 1904-01-01.
    public static func date(_ t: UInt32) -> Date {
        let local = Date(timeIntervalSince1970: TimeInterval(t) - 2_082_844_800)
        return local.addingTimeInterval(-TimeInterval(TimeZone.current.secondsFromGMT(for: local)))
    }
}

/// One fork of a file, mapped through its extents (including the extents overflow file).
public final class Fork: @unchecked Sendable {
    public let logicalSize: UInt64
    let runs: [(byteOffset: UInt64, deviceOffset: UInt64, length: UInt64)]
    let device: BlockDevice

    init(volume: HFSVolume, info: ForkInfo, fileID: UInt32, isResource: Bool) throws {
        device = volume.device
        logicalSize = UInt64(info.logicalSize)
        let bs = UInt64(volume.mdb.allocationBlockSize)
        let needed = (UInt64(max(info.physicalSize, info.logicalSize)) + bs - 1) / bs
        var extents = info.extents.filter { $0.count > 0 }
        var have = extents.reduce(UInt64(0)) { $0 + UInt64($1.count) }
        while have < needed {
            guard let more = volume.overflow[OverflowKey(fileID: fileID, resource: isResource, start: UInt16(truncatingIfNeeded: have))] else {
                throw HFSError.corrupt("file \(fileID) is missing extents (\(have) of \(needed) blocks)")
            }
            let real = more.filter { $0.count > 0 }
            guard !real.isEmpty else { throw HFSError.corrupt("empty overflow extent record for file \(fileID)") }
            extents += real
            have += real.reduce(0) { $0 + UInt64($1.count) }
        }
        var runs: [(UInt64, UInt64, UInt64)] = []
        var pos: UInt64 = 0
        for e in extents {
            let len = UInt64(e.count) * bs
            runs.append((pos, volume.blockOffset(e.start), len))
            pos += len
        }
        self.runs = runs
    }

    /// Reads up to `count` bytes at `offset`; shorter at end of fork.
    public func read(at offset: UInt64, count: Int) throws -> Data {
        guard offset < logicalSize, count > 0 else { return Data() }
        let end = min(logicalSize, offset + UInt64(count))
        var out = Data(capacity: Int(end - offset))
        var pos = offset
        for r in runs where pos < end && pos < r.byteOffset + r.length {
            guard pos >= r.byteOffset else { continue }
            let n = min(end, r.byteOffset + r.length) - pos
            out.append(try device.read(at: r.deviceOffset + (pos - r.byteOffset), count: Int(n)))
            pos += n
        }
        guard pos == end else { throw HFSError.corrupt("fork shorter than its logical size") }
        return out
    }

    public func readAll() throws -> Data { try read(at: 0, count: Int(logicalSize)) }
}

struct OverflowKey: Hashable { let fileID: UInt32; let resource: Bool; let start: UInt16 }

/// HFS B-tree (512-byte nodes) over a fork.
final class BTree {
    struct Node {
        let data: Data
        var fLink: UInt32 { data.be32(0) }
        var kind: Int8 { Int8(bitPattern: data.u8(8)) }
        var count: Int { Int(data.be16(10)) }
        func record(_ i: Int) -> Data {
            let size = data.count
            let start = Int(data.be16(size - 2 * (i + 1)))
            let end = Int(data.be16(size - 2 * (i + 2)))
            guard start >= 14, start <= end, end <= size - 2 * (count + 1) else { return Data() }
            return data.subdata(in: data.startIndex + start ..< data.startIndex + end)
        }
    }

    let fork: Fork
    let nodeSize: Int
    let root: UInt32
    let firstLeaf: UInt32
    let depth: Int

    init(fork: Fork) throws {
        self.fork = fork
        let head = try fork.read(at: 0, count: 512)
        guard head.count == 512, Int8(bitPattern: head.u8(8)) == 1 else { throw HFSError.corrupt("B-tree header node") }
        depth = Int(head.be16(14))
        root = head.be32(16)
        firstLeaf = head.be32(24)
        nodeSize = Int(head.be16(32))
        guard nodeSize >= 512, nodeSize % 512 == 0 else { throw HFSError.corrupt("B-tree node size \(nodeSize)") }
    }

    func node(_ n: UInt32) throws -> Node {
        let d = try fork.read(at: UInt64(n) * UInt64(nodeSize), count: nodeSize)
        guard d.count == nodeSize else { throw HFSError.corrupt("B-tree node \(n) out of range") }
        let node = Node(data: d)
        guard node.count <= nodeSize / 2 else { throw HFSError.corrupt("B-tree node \(n) record count") }
        return node
    }

    /// Key length byte + key, padded to an even length.
    static func dataOffset(_ rec: Data) -> Int { (Int(rec.u8(0)) + 2) & ~1 }

    /// Descends to the leaf that would contain the first key not less than the search key and returns that leaf
    /// number. `isAtOrBefore(record)` must report whether a key is <= the search key.
    func leaf(where isAtOrBefore: (Data) -> Bool) throws -> UInt32 {
        var n = root
        for _ in 0 ..< 16 {
            guard n != 0 else { return firstLeaf }
            let node = try node(n)
            if node.kind == -1 { return n }
            guard node.kind == 0 else { throw HFSError.corrupt("unexpected node kind \(node.kind)") }
            var child: UInt32?
            for i in 0 ..< node.count {
                let r = node.record(i)
                guard r.count >= 1, r.u8(0) > 0 else { continue }
                if child == nil || isAtOrBefore(r) {
                    let o = BTree.dataOffset(r)
                    guard o + 4 <= r.count else { continue }
                    child = r.be32(o)
                } else { break }
            }
            guard let c = child else { throw HFSError.corrupt("empty index node \(n)") }
            n = c
        }
        throw HFSError.corrupt("B-tree too deep")
    }

    /// Iterates leaf records from `start` across sibling links until `body` returns false.
    func forEachRecord(from start: UInt32, _ body: (Data) throws -> Bool) throws {
        var n = start
        var guardCount = 0
        while n != 0 {
            guardCount += 1
            if guardCount > 1_000_000 { throw HFSError.corrupt("leaf chain loop") }
            let node = try node(n)
            guard node.kind == -1 else { throw HFSError.corrupt("expected leaf node \(n)") }
            for i in 0 ..< node.count {
                let r = node.record(i)
                guard r.count > 0, r.u8(0) > 0 else { continue }
                if try !body(r) { return }
            }
            n = node.fLink
        }
    }
}

/// A mounted (read-only) HFS Standard volume.
public final class HFSVolume: @unchecked Sendable {
    public static let rootParentID: UInt32 = 1
    public static let rootID: UInt32 = 2

    public let device: BlockDevice
    public let offset: UInt64
    public let mdb: MasterDirectoryBlock
    var overflow: [OverflowKey: [Extent]] = [:]
    private var catalog: BTree!

    public var name: String { MacRoman.decode(mdb.rawName) }
    public var totalBytes: UInt64 { UInt64(mdb.allocationBlockCount) * UInt64(mdb.allocationBlockSize) }
    public var freeBytes: UInt64 { UInt64(mdb.freeBlocks) * UInt64(mdb.allocationBlockSize) }

    public init(device: BlockDevice, offset: UInt64 = 0) throws {
        self.device = device
        self.offset = offset
        mdb = try MasterDirectoryBlock(device.read(at: offset + 1024, count: 162))
        if mdb.extentsFileSize > 0 {
            let xt = try Fork(volume: self, info: ForkInfo(logicalSize: mdb.extentsFileSize, physicalSize: mdb.extentsFileSize, extents: mdb.extentsFileExtents), fileID: 3, isResource: false)
            let tree = try BTree(fork: xt)
            if tree.firstLeaf != 0 {
                try tree.forEachRecord(from: tree.firstLeaf) { r in
                    guard r.count >= 8 + 12, r.u8(0) >= 7 else { return true }
                    let key = OverflowKey(fileID: r.be32(2), resource: r.u8(1) == 0xFF, start: r.be16(6))
                    overflow[key] = extentRecord(r, BTree.dataOffset(r))
                    return true
                }
            }
        }
        let ct = try Fork(volume: self, info: ForkInfo(logicalSize: mdb.catalogFileSize, physicalSize: mdb.catalogFileSize, extents: mdb.catalogFileExtents), fileID: 4, isResource: false)
        catalog = try BTree(fork: ct)
    }

    /// Opens the first HFS Standard volume found on a device or image.
    public convenience init(device: BlockDevice, location: VolumeLocation) throws {
        guard location.kind == .hfs else { throw HFSError.notHFS("\(location.kind.rawValue) volumes are mounted by macOS itself") }
        try self.init(device: device, offset: location.offset)
    }

    func blockOffset(_ block: UInt16) -> UInt64 {
        offset + UInt64(mdb.firstAllocationBlock) * 512 + UInt64(block) * UInt64(mdb.allocationBlockSize)
    }

    // MARK: Catalog

    static func keyParent(_ r: Data) -> UInt32 { r.be32(2) }
    static func keyName(_ r: Data) -> [UInt8] {
        guard r.count >= 7 else { return [] }
        let n = min(Int(r.u8(6)), 31, r.count - 7)
        return r.bytes(7, max(0, n))
    }

    /// Calls `body` with each leaf record whose parent ID is `parent`, starting with its thread record.
    private func records(withParent parent: UInt32, _ body: (Data) throws -> Bool) throws {
        let leaf = try catalog.leaf { r in
            let p = HFSVolume.keyParent(r)
            return p < parent || (p == parent && r.u8(6) == 0)
        }
        try catalog.forEachRecord(from: leaf) { r in
            guard r.count >= 7 else { return true }
            let p = HFSVolume.keyParent(r)
            if p < parent { return true }
            if p > parent { return false }
            return try body(r)
        }
    }

    private func entry(from r: Data) -> CatalogEntry? {
        let o = BTree.dataOffset(r)
        guard o + 2 <= r.count else { return nil }
        let d = r.subdata(in: r.startIndex + o ..< r.endIndex)
        let parent = HFSVolume.keyParent(r), name = HFSVolume.keyName(r)
        let none = ForkInfo(logicalSize: 0, physicalSize: 0, extents: [])
        switch d.u8(0) {
        case 1 where d.count >= 70:
            return CatalogEntry(kind: .directory, parentID: parent, id: d.be32(6), rawName: name,
                                createDate: d.be32(10), modifyDate: d.be32(14), backupDate: d.be32(18),
                                finderInfo: d.bytes(22, 32), flags: d.be16(2), valence: d.be16(4),
                                dataFork: none, resourceFork: none)
        case 2 where d.count >= 98:
            return CatalogEntry(kind: .file, parentID: parent, id: d.be32(20), rawName: name,
                                createDate: d.be32(44), modifyDate: d.be32(48), backupDate: d.be32(52),
                                finderInfo: d.bytes(4, 16) + d.bytes(56, 16), flags: UInt16(d.u8(2)), valence: 0,
                                dataFork: ForkInfo(logicalSize: d.be32(26), physicalSize: d.be32(30), extents: extentRecord(d, 74)),
                                resourceFork: ForkInfo(logicalSize: d.be32(36), physicalSize: d.be32(40), extents: extentRecord(d, 86)))
        default:
            return nil
        }
    }

    /// Items in a folder, in catalog order.
    public func contents(ofDirectory id: UInt32) throws -> [CatalogEntry] {
        var out: [CatalogEntry] = []
        try records(withParent: id) { r in
            if r.u8(6) > 0, let e = entry(from: r) { out.append(e) }
            return true
        }
        return out
    }

    /// Finds `name` (case-insensitive, POSIX ":" or Mac "/" spelling) in a folder.
    public func lookup(_ name: String, in parent: UInt32) throws -> CatalogEntry? {
        let wanted = name.replacingOccurrences(of: ":", with: "/")
        var hit: CatalogEntry?
        try records(withParent: parent) { r in
            guard r.u8(6) > 0 else { return true }
            let n = MacRoman.decode(HFSVolume.keyName(r))
            if n.compare(wanted, options: [.caseInsensitive]) == .orderedSame {
                hit = entry(from: r)
                return false
            }
            return true
        }
        return hit
    }

    /// Looks an item up by catalog node ID through its thread record.
    public func entry(id: UInt32) throws -> CatalogEntry {
        var thread: (parent: UInt32, name: [UInt8])?
        try records(withParent: id) { r in
            let o = BTree.dataOffset(r)
            if r.u8(6) == 0, o + 15 <= r.count, r.u8(o) == 3 || r.u8(o) == 4 {
                thread = (r.be32(o + 10), r.pascal(o + 14, max: min(31, r.count - o - 15)))
            }
            return false
        }
        // Files only have thread records when their fThdFlag is set; otherwise scan the leaves once.
        guard let t = try thread ?? fileLocation(id) else { throw HFSError.notFound("catalog node \(id)") }
        var hit: CatalogEntry?
        try records(withParent: t.parent) { r in
            if HFSVolume.keyName(r) == t.name, let e = entry(from: r), e.id == id { hit = e; return false }
            return true
        }
        guard let e = hit else { throw HFSError.notFound("catalog node \(id)") }
        return e
    }

    private var fileLocations: [UInt32: (parent: UInt32, name: [UInt8])]?
    private let fileLocationsLock = NSLock()

    private func fileLocation(_ id: UInt32) throws -> (parent: UInt32, name: [UInt8])? {
        fileLocationsLock.lock(); defer { fileLocationsLock.unlock() }
        if fileLocations == nil {
            var map: [UInt32: (UInt32, [UInt8])] = [:]
            try catalog.forEachRecord(from: catalog.firstLeaf) { r in
                let o = BTree.dataOffset(r)
                if r.u8(6) > 0, o + 24 <= r.count, r.u8(o) == 2 { map[r.be32(o + 20)] = (HFSVolume.keyParent(r), HFSVolume.keyName(r)) }
                return true
            }
            fileLocations = map
        }
        return fileLocations?[id]
    }

    /// Calls `body` with every file on the volume, in catalog order.
    public func forEachFile(_ body: (CatalogEntry) throws -> Void) throws {
        try catalog.forEachRecord(from: catalog.firstLeaf) { r in
            if r.u8(6) > 0, let e = entry(from: r), !e.isDirectory { try body(e) }
            return true
        }
    }

    public func rootDirectory() throws -> CatalogEntry { try entry(id: HFSVolume.rootID) }

    /// Resolves a POSIX-style path ("/", "/System Folder/Finder").
    public func entry(path: String) throws -> CatalogEntry {
        var cur = try rootDirectory()
        for comp in path.split(separator: "/") where !comp.isEmpty {
            guard cur.isDirectory else { throw HFSError.notADirectory(cur.posixName) }
            guard let next = try lookup(String(comp), in: cur.id) else { throw HFSError.notFound(path) }
            cur = next
        }
        return cur
    }

    public func dataFork(of e: CatalogEntry) throws -> Fork {
        try Fork(volume: self, info: e.dataFork, fileID: e.id, isResource: false)
    }

    public func resourceFork(of e: CatalogEntry) throws -> Fork {
        try Fork(volume: self, info: e.resourceFork, fileID: e.id, isResource: true)
    }
}
