import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Converts classic icon families (ICN#, icl8, icl4, ics#, ics8, ics4) into an icns that modern Finder can draw.
public enum ClassicIcon {
    /// The resource ID of a file's custom icon family, and of the icns that macOS reads for a custom icon.
    public static let customIconID: Int16 = -16455

    /// icns files built from the family with resource ID `id`, or nil when the family has no icon: every size up to
    /// 512 px, and a compact one up to 128 px for forks near the size macOS can read (see `namedForkLimit`).
    public static func icns(from rf: ResourceFile, id: Int16) throws -> (full: Data, compact: Data)? {
        let large = try pixels(rf, id, size: 32, mono: "ICN#", c8: "icl8", c4: "icl4")
        let small = try pixels(rf, id, size: 16, mono: "ics#", c8: "ics8", c4: "ics4")
        guard let l = large ?? small, let s = small ?? large else { return nil }
        // Classic icons are pixel art: scale by whole multiples without smoothing.
        let elements: [(String, [UInt8], Int, Int)] = [
            ("icp4", s.rgba, s.size, 16), ("ic11", s.rgba, s.size, 32),
            ("icp5", l.rgba, l.size, 32), ("ic12", l.rgba, l.size, 64), ("ic07", l.rgba, l.size, 128),
            ("ic08", l.rgba, l.size, 256), ("ic09", l.rgba, l.size, 512),
        ]
        var full = Data(), compact = Data()
        for (type, rgba, size, out) in elements {
            guard let png = png(rgba, size: size, scaledTo: out) else { return nil }
            let element = ResourceFile.be32(ResourceFile.code(type)) + ResourceFile.be32(UInt32(8 + png.count)) + png
            full += element
            if out <= 128 { compact += element }
        }
        let container = { (body: Data) in ResourceFile.be32(ResourceFile.code("icns")) + ResourceFile.be32(UInt32(8 + body.count)) + body }
        return (container(full), container(compact))
    }

    /// RGBA pixels from the best color depth present, masked by the 1-bit icon's mask.
    static func pixels(_ rf: ResourceFile, _ id: Int16, size n: Int, mono: String, c8: String, c4: String) throws -> (rgba: [UInt8], size: Int)? {
        let count = n * n
        let bw = try rf.data(mono, id).flatMap { $0.count >= count / 4 ? $0 : nil }
        func bit(_ d: Data, _ base: Int, _ i: Int) -> Bool { d.u8(base + i / 8) & (0x80 >> (i % 8)) != 0 }
        let color: (Int) -> UInt32
        if let d = try rf.data(c8, id), d.count >= count {
            color = { palette8[Int(d.u8($0))] }
        } else if let d = try rf.data(c4, id), d.count >= count / 2 {
            color = { palette4[Int(d.u8($0 / 2) >> ($0 % 2 == 0 ? 4 : 0) & 0x0F)] }
        } else if let bw {
            color = { bit(bw, 0, $0) ? 0x000000 : 0xFFFFFF }
        } else {
            return nil
        }
        var rgba = [UInt8](repeating: 0, count: count * 4)
        for i in 0 ..< count where bw.map({ bit($0, count / 8, i) }) ?? true {
            let c = color(i)
            rgba[i * 4] = UInt8(c >> 16); rgba[i * 4 + 1] = UInt8(c >> 8 & 0xFF); rgba[i * 4 + 2] = UInt8(c & 0xFF); rgba[i * 4 + 3] = 255
        }
        return (rgba, n)
    }

    static func png(_ rgba: [UInt8], size n: Int, scaledTo out: Int) -> Data? {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let image = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let ctx = CGContext(data: nil, width: out, height: out, bitsPerComponent: 8, bytesPerRow: out * 4, space: space, bitmapInfo: info)
        else { return nil }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: out, height: out))
        let data = NSMutableData()
        guard let scaled = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, scaled, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// The standard 8-bit system palette (clut 8).
    static let palette8: [UInt32] = {
        let steps: [UInt32] = [0xFF, 0xCC, 0x99, 0x66, 0x33, 0x00]
        var p: [UInt32] = []
        for r in steps { for g in steps { for b in steps { p.append(r << 16 | g << 8 | b) } } }
        p.removeLast() // black is entry 255
        let ramp: [UInt32] = [0xEE, 0xDD, 0xBB, 0xAA, 0x88, 0x77, 0x55, 0x44, 0x22, 0x11]
        p += ramp.map { $0 << 16 } + ramp.map { $0 << 8 } + ramp + ramp.map { $0 * 0x010101 }
        return p + [0]
    }()

    /// The standard 4-bit system palette (clut 4).
    static let palette4: [UInt32] = [
        0xFFFFFF, 0xFCF305, 0xFF6402, 0xDD0806, 0xF20884, 0x4600A5, 0x0000D4, 0x02ABEA,
        0x1FB714, 0x006411, 0x562C05, 0x90713A, 0xC0C0C0, 0x808080, 0x404040, 0x000000,
    ]
}

/// Finds the icon the classic Finder would show for a file and converts it for modern Finder, which only draws
/// an icns stored as the custom icon (resource icns -16455 plus the kHasCustomIcon Finder flag).
public final class IconSynthesizer: @unchecked Sendable {
    struct IconRef: Hashable { let file: UInt32; let icon: Int16 }

    typealias Icons = (full: Data, compact: Data)

    static let hasCustomIcon: UInt16 = 0x0400
    static let hasBundle: UInt16 = 0x2000
    /// The largest resource fork macOS can read through `..namedfork/rsrc`, which is how Finder loads custom icons:
    /// the kernel copies the com.apple.ResourceFork xattr in 128 KiB pieces, and FSKit's getxattr has no offset to
    /// serve a piece with, so larger values fail with ERANGE. (getxattr of the whole value works at any size.)
    public static let namedForkLimit = 128 * 1024

    let volume: HFSVolume
    private let lock = NSLock()
    private var byItem: [UInt32: Data?] = [:]
    private var converted: [IconRef: Icons?] = [:]
    /// creator → files with a bundle whose BNDL hasn't been read yet.
    private var unread: [UInt32: ArraySlice<CatalogEntry>]?
    /// creator → file type → application and icon family, from the BNDLs read so far.
    private var bundles: [UInt32: [UInt32: (CatalogEntry, IconRef)]] = [:]

    public init(volume: HFSVolume) { self.volume = volume }

    static func finderFlags(_ e: CatalogEntry) -> UInt16 { UInt16(e.finderInfo[8]) << 8 | UInt16(e.finderInfo[9]) }

    /// The icns to show for `e`, or nil when classic Finder would show a generic icon, the file already has one,
    /// or its resource fork with the icon added would be too large for Finder to read.
    public func icns(for e: CatalogEntry) -> Data? {
        guard !e.isDirectory else { return nil } // folder custom icons live in their "Icon\r" file
        // Room left for the icns, its length word and its new map entries (or a whole new fork).
        let room = Self.namedForkLimit - Int(e.resourceFork.logicalSize) - (e.resourceFork.logicalSize > 0 ? 64 : ResourceFile.empty.count + 64)
        guard room > 0 else { return nil }
        lock.lock(); defer { lock.unlock() }
        if let cached = byItem[e.id] { return cached }
        let icons = (try? resolve(e)) ?? nil
        let icon = icons.flatMap { $0.full.count <= room ? $0.full : $0.compact.count <= room ? $0.compact : nil }
        byItem[e.id] = icon
        return icon
    }

    /// The file's resource fork with `icon` added as resource icns -16455.
    public func resourceFork(of e: CatalogEntry, adding icon: Data) throws -> Data {
        let rf = e.resourceFork.logicalSize > 0 ? try ResourceFile(fork: volume.resourceFork(of: e)) : try ResourceFile(data: ResourceFile.empty)
        return try rf.adding("icns", id: ClassicIcon.customIconID, data: icon)
    }

    private func resolve(_ e: CatalogEntry) throws -> Icons? {
        let flags = Self.finderFlags(e)
        let creator = ResourceFile.code(e.creator), type = ResourceFile.code(e.fileType)
        if e.resourceFork.logicalSize > 0, flags & (Self.hasCustomIcon | Self.hasBundle) != 0 {
            let rf = try ResourceFile(fork: volume.resourceFork(of: e))
            if flags & Self.hasCustomIcon != 0 {
                if rf.contains("icns", ClassicIcon.customIconID) { return nil }
                if let icons = try ClassicIcon.icns(from: rf, id: ClassicIcon.customIconID) { return icons }
            }
            if flags & Self.hasBundle != 0, let b = try Self.bundle(rf), b.owner == creator, let id = b.icons[type] {
                return try converted(IconRef(file: e.id, icon: id)) { rf }
            }
        }
        guard let (app, ref) = try appIcon(creator: creator, type: type) else { return nil }
        return try converted(ref) { try ResourceFile(fork: volume.resourceFork(of: app)) }
    }

    private func converted(_ ref: IconRef, _ file: () throws -> ResourceFile) throws -> Icons? {
        if let cached = converted[ref] { return cached }
        let icons = try ClassicIcon.icns(from: file(), id: ref.icon)
        converted[ref] = icons
        return icons
    }

    /// The application whose BNDL gives `type` an icon. Candidates come from the catalog alone (files with a bundle
    /// and the same creator), and their BNDLs are read only until one answers: the disc may be a slow optical drive.
    private func appIcon(creator: UInt32, type: UInt32) throws -> (CatalogEntry, IconRef)? {
        if unread == nil {
            var files: [UInt32: ArraySlice<CatalogEntry>] = [:]
            try volume.forEachFile { e in
                if Self.finderFlags(e) & Self.hasBundle != 0, e.resourceFork.logicalSize > 0 {
                    files[ResourceFile.code(e.creator), default: []].append(e)
                }
            }
            unread = files
        }
        while bundles[creator]?[type] == nil, let e = unread?[creator]?.popFirst() {
            guard let rf = try? ResourceFile(fork: volume.resourceFork(of: e)), let b = try? Self.bundle(rf), b.owner == creator else { continue }
            for (t, icon) in b.icons where bundles[creator]?[t] == nil {
                bundles[creator, default: [:]][t] = (e, IconRef(file: e.id, icon: icon))
            }
        }
        return bundles[creator]?[type]
    }

    /// The BNDL's owner signature and its file type → ICN# family mapping (Inside Macintosh: Toolbox Essentials, 7-55).
    static func bundle(_ rf: ResourceFile) throws -> (owner: UInt32, icons: [UInt32: Int16])? {
        guard let id = rf.refs.first(where: { $0.type == ResourceFile.code("BNDL") })?.id,
              let b = try rf.data("BNDL", id), b.count >= 8 else { return nil }
        var lists: [UInt32: [Int16: Int16]] = [:]
        var o = 8
        for _ in 0 ... Int(b.be16(6)) {
            guard o + 6 <= b.count else { break }
            let type = b.be32(o), n = Int(b.be16(o + 4)) + 1
            o += 6
            var m: [Int16: Int16] = [:]
            for _ in 0 ..< n where o + 4 <= b.count {
                m[Int16(bitPattern: b.be16(o))] = Int16(bitPattern: b.be16(o + 2))
                o += 4
            }
            lists[type] = m
        }
        var icons: [UInt32: Int16] = [:]
        for fref in (lists[ResourceFile.code("FREF")] ?? [:]).values {
            guard let f = try rf.data("FREF", fref), f.count >= 6,
                  let icon = lists[ResourceFile.code("ICN#")]?[Int16(bitPattern: f.be16(4))] else { continue }
            icons[f.be32(0)] = icon
        }
        return (b.be32(0), icons)
    }
}
