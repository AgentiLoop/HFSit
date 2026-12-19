import Foundation

public enum HFSError: Error, CustomStringConvertible, Equatable {
    case io(String)
    case notHFS(String)
    case corrupt(String)
    case notFound(String)
    case notADirectory(String)

    public var description: String {
        switch self {
        case .io(let s): return "I/O error: \(s)"
        case .notHFS(let s): return "Not an HFS volume: \(s)"
        case .corrupt(let s): return "Corrupt volume: \(s)"
        case .notFound(let s): return "Not found: \(s)"
        case .notADirectory(let s): return "Not a directory: \(s)"
        }
    }
}

/// Raw storage that can only be read in whole sectors (a disk device, an FSKit block resource, a file).
public protocol SectorReader: AnyObject, Sendable {
    var sectorSize: Int { get }
    var size: UInt64 { get }
    /// `offset` and `buffer.count` are multiples of `sectorSize`.
    func readSectors(at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer) throws
}

/// Byte-addressable, cached, thread-safe view over a `SectorReader`.
public final class BlockDevice: @unchecked Sendable {
    public let reader: SectorReader
    public var size: UInt64 { reader.size }
    private let chunkSize: Int
    private let maxChunks: Int
    private var cache: [UInt64: Data] = [:]
    private var order: [UInt64] = []
    private let lock = NSLock()

    public init(reader: SectorReader, chunkSize: Int = 32 * 1024, maxChunks: Int = 512) {
        self.reader = reader
        let s = reader.sectorSize
        self.chunkSize = max(s, (chunkSize / s) * s)
        self.maxChunks = maxChunks
    }

    public convenience init(path: String) throws {
        self.init(reader: try FileSectorReader(path: path))
    }

    private func chunk(_ index: UInt64) throws -> Data {
        lock.lock(); defer { lock.unlock() }
        if let d = cache[index] { return d }
        let start = index * UInt64(chunkSize)
        guard start < size else { throw HFSError.io("read past end of device at \(start)") }
        let s = UInt64(reader.sectorSize)
        let remaining = size - start
        let len = Int(min(UInt64(chunkSize), (remaining + s - 1) / s * s))
        var d = Data(count: len)
        try d.withUnsafeMutableBytes { try reader.readSectors(at: start, into: $0) }
        cache[index] = d
        order.append(index)
        if order.count > maxChunks { cache[order.removeFirst()] = nil }
        return d
    }

    public func read(at offset: UInt64, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        guard offset + UInt64(count) <= size else {
            throw HFSError.io("read of \(count) bytes at \(offset) past end of device (\(size))")
        }
        var out = Data(capacity: count)
        var pos = offset
        let end = offset + UInt64(count)
        while pos < end {
            let idx = pos / UInt64(chunkSize)
            let c = try chunk(idx)
            let inChunk = Int(pos - idx * UInt64(chunkSize))
            let n = min(c.count - inChunk, Int(end - pos))
            out.append(c[c.startIndex + inChunk ..< c.startIndex + inChunk + n])
            pos += UInt64(n)
        }
        return out
    }
}

/// Reads an image file or a /dev/(r)disk node.
public final class FileSectorReader: SectorReader, @unchecked Sendable {
    public let sectorSize: Int
    public let size: UInt64
    private let fd: Int32

    public init(path: String) throws {
        fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw HFSError.io("\(path): \(String(cString: strerror(errno)))") }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw HFSError.io("\(path): fstat failed") }
        if (st.st_mode & S_IFMT) == S_IFREG {
            sectorSize = 512
            size = UInt64(st.st_size)
        } else {
            var bs: UInt32 = 0
            var count: UInt64 = 0
            // DKIOCGETBLOCKSIZE / DKIOCGETBLOCKCOUNT
            guard ioctl(fd, 0x4004_6418, &bs) == 0, ioctl(fd, 0x4008_6419, &count) == 0 else {
                throw HFSError.io("\(path): cannot query device geometry")
            }
            sectorSize = Int(bs)
            size = count * UInt64(bs)
        }
    }

    deinit { close(fd) }

    public func readSectors(at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer) throws {
        var done = 0
        while done < buffer.count {
            let n = pread(fd, buffer.baseAddress! + done, buffer.count - done, off_t(offset) + off_t(done))
            if n < 0 { throw HFSError.io(String(cString: strerror(errno))) }
            if n == 0 {
                // Short final sector of a regular file: zero-fill.
                memset(buffer.baseAddress! + done, 0, buffer.count - done)
                return
            }
            done += n
        }
    }
}

/// In-memory image, used by tests and for converted images.
public final class DataSectorReader: SectorReader, @unchecked Sendable {
    public let sectorSize: Int
    public let data: Data
    public var size: UInt64 { UInt64(data.count) }

    public init(_ data: Data, sectorSize: Int = 512) {
        self.data = data
        self.sectorSize = sectorSize
    }

    public func readSectors(at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer) throws {
        let start = Int(offset)
        let n = max(0, min(buffer.count, data.count - start))
        if n > 0 { data.copyBytes(to: buffer, from: start ..< start + n) }
        if n < buffer.count { memset(buffer.baseAddress! + n, 0, buffer.count - n) }
    }
}

extension Data {
    @inline(__always) func u8(_ o: Int) -> UInt8 { self[startIndex + o] }
    @inline(__always) func be16(_ o: Int) -> UInt16 {
        UInt16(self[startIndex + o]) << 8 | UInt16(self[startIndex + o + 1])
    }
    @inline(__always) func be32(_ o: Int) -> UInt32 {
        UInt32(be16(o)) << 16 | UInt32(be16(o + 2))
    }
    func bytes(_ o: Int, _ n: Int) -> [UInt8] { [UInt8](self[startIndex + o ..< startIndex + o + n]) }
    /// Pascal string at `o` with at most `max` characters.
    func pascal(_ o: Int, max: Int) -> [UInt8] {
        let n = Swift.min(Int(u8(o)), max)
        return bytes(o + 1, n)
    }
}
