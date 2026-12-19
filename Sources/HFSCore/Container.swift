import Foundation

/// Where a file system lives inside a disk, disc or image.
public struct VolumeLocation: Equatable, CustomStringConvertible, Sendable {
    public enum Kind: String, Sendable { case hfs = "HFS", hfsPlus = "HFS+", hfsWrappedPlus = "HFS+ (HFS wrapper)" }
    public let kind: Kind
    public let offset: UInt64
    public let length: UInt64
    /// How it was found, e.g. "raw", "Apple partition map #2 \"MacOS\"", "DiskCopy 4.2".
    public let container: String

    public var description: String { "\(kind.rawValue) at \(offset) (\(length) bytes) via \(container)" }
}

public enum ContainerScanner {
    static let hfsSig: UInt16 = 0x4244   // "BD"
    static let hfsPlusSig: UInt16 = 0x482B // "H+"
    static let hfsxSig: UInt16 = 0x4858  // "HX"

    /// Finds every HFS/HFS+ volume on the device: raw, DiskCopy 4.2, Apple partition map (512 or 2048-byte blocks).
    public static func scan(_ dev: BlockDevice) throws -> [VolumeLocation] {
        var found: [VolumeLocation] = []
        if let dc = try diskCopy42(dev) {
            found += try scan(dev, base: dc.offset, length: dc.length, label: "DiskCopy 4.2")
        }
        if found.isEmpty { found = try scan(dev, base: 0, length: dev.size, label: nil) }
        return found
    }

    static func scan(_ dev: BlockDevice, base: UInt64, length: UInt64, label: String?) throws -> [VolumeLocation] {
        var found: [VolumeLocation] = []
        func add(_ loc: VolumeLocation) { if !found.contains(where: { $0.offset == loc.offset }) { found.append(loc) } }

        if let k = try kind(dev, at: base, limit: base + length) {
            add(VolumeLocation(kind: k, offset: base, length: length, container: label ?? "raw"))
        }
        for p in try applePartitions(dev, base: base, length: length) where p.type == "Apple_HFS" || p.type == "Apple_HFSX" {
            if let k = try kind(dev, at: p.offset, limit: base + length) {
                let via = (label.map { $0 + ", " } ?? "") + "Apple partition map #\(p.index) \"\(p.name)\""
                add(VolumeLocation(kind: k, offset: p.offset, length: min(p.length, base + length - p.offset), container: via))
            }
        }
        return found
    }

    static func kind(_ dev: BlockDevice, at offset: UInt64, limit: UInt64) throws -> VolumeLocation.Kind? {
        guard offset + 1024 + 162 <= min(limit, dev.size) else { return nil }
        let mdb = try dev.read(at: offset + 1024, count: 162)
        switch mdb.be16(0) {
        case hfsSig: return mdb.be16(124) == hfsPlusSig ? .hfsWrappedPlus : .hfs
        case hfsPlusSig, hfsxSig: return .hfsPlus
        default: return nil
        }
    }

    /// DiskCopy 4.2 header: 84 bytes, then the raw disk data.
    static func diskCopy42(_ dev: BlockDevice) throws -> (offset: UInt64, length: UInt64)? {
        guard dev.size >= 84 + 1024 else { return nil }
        let h = try dev.read(at: 0, count: 84)
        let dataSize = UInt64(h.be32(64)), tagSize = UInt64(h.be32(68))
        guard h.u8(0) <= 63, h.be16(82) == 0x0100, dataSize > 0, 84 + dataSize + tagSize <= dev.size + 512 else { return nil }
        return (84, min(dataSize, dev.size - 84))
    }

    struct ApplePartition { let index: Int; let name: String; let type: String; let offset: UInt64; let length: UInt64 }

    /// Apple partition map. Entries are normally 512 bytes apart with start/count in 512-byte units, but CD-ROM
    /// masters often use the driver descriptor's 2048-byte block size for one or both, so every combination is tried.
    static func applePartitions(_ dev: BlockDevice, base: UInt64, length: UInt64) throws -> [ApplePartition] {
        guard length >= 4096 else { return [] }
        let ddm = try dev.read(at: base, count: 512)
        let ddmBlock = ddm.be16(0) == 0x4552 ? UInt64(ddm.be16(2)) : 512
        let sizes = Set([512, ddmBlock].filter { $0 >= 512 && $0 % 512 == 0 && $0 <= 4096 })
        var result: [ApplePartition] = []
        for spacing in sizes.sorted() {
            guard base + spacing + 512 <= base + length else { continue }
            let first = try dev.read(at: base + spacing, count: 512)
            guard first.be16(0) == 0x504D else { continue } // "PM"
            let count = min(Int(first.be32(4)), 256)
            for i in 0 ..< count {
                let at = base + spacing * UInt64(i + 1)
                guard at + 512 <= base + length else { break }
                let e = try dev.read(at: at, count: 512)
                guard e.be16(0) == 0x504D else { break }
                let name = String(bytes: e.bytes(16, 32).prefix { $0 != 0 }, encoding: .macOSRoman) ?? ""
                let type = String(bytes: e.bytes(48, 32).prefix { $0 != 0 }, encoding: .macOSRoman) ?? ""
                for unit in sizes.sorted() {
                    let off = base + UInt64(e.be32(8)) * unit
                    result.append(ApplePartition(index: i + 1, name: name, type: type, offset: off, length: UInt64(e.be32(12)) * unit))
                }
            }
            if !result.isEmpty { break }
        }
        return result
    }
}
