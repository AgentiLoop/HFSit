import Foundation
import FSKit
import HFSCore

/// One catalog node. FSKit keeps these alive while the kernel references the vnode.
final class HFSItem: FSItem {
    let entry: CatalogEntry
    init(_ entry: CatalogEntry) { self.entry = entry }
}

/// Read-only FSKit volume over an HFS Standard volume.
final class HFSmeVolume: FSVolume, FSVolume.Operations, FSVolume.ReadWriteOperations, FSVolume.XattrOperations {
    static let finderInfoName = "com.apple.FinderInfo"
    static let resourceForkName = "com.apple.ResourceFork"

    let hfs: HFSVolume
    let icons: IconSynthesizer
    private let forksWithIcons = NSCache<NSNumber, NSData>()

    init(_ hfs: HFSVolume) {
        self.hfs = hfs
        icons = IconSynthesizer(volume: hfs)
        forksWithIcons.totalCostLimit = 32 * 1024 * 1024
        super.init(volumeID: FSVolume.Identifier(uuid: hfs.stableUUID), volumeName: FSFileName(string: hfs.name))
    }

    private static var readOnly: Error { fs_errorForPOSIXError(EROFS) }

    private func item(_ i: FSItem) throws -> CatalogEntry {
        guard let h = i as? HFSItem else { throw fs_errorForPOSIXError(EINVAL) }
        return h.entry
    }

    private func posix(_ e: Error) -> Error {
        switch e as? HFSError {
        case .notFound?: return fs_errorForPOSIXError(ENOENT)
        case .notADirectory?: return fs_errorForPOSIXError(ENOTDIR)
        case .some: return fs_errorForPOSIXError(EIO)
        case nil: return e
        }
    }

    // MARK: PathConf

    var maximumLinkCount: Int { 1 }
    var maximumNameLength: Int { 31 }
    var restrictsOwnershipChanges: Bool { true }
    var truncatesLongNames: Bool { false }
    var maximumXattrSize: Int { 16 * 1024 * 1024 }
    var maximumFileSize: UInt64 { UInt64(UInt32.max) }

    // MARK: Common

    var supportedVolumeCapabilities: FSVolume.SupportedCapabilities {
        let c = FSVolume.SupportedCapabilities()
        c.supportsPersistentObjectIDs = true
        c.supportsHiddenFiles = true
        c.supportsFastStatFS = true
        c.doesNotSupportSettingFilePermissions = true
        c.caseFormat = .insensitiveCasePreserving
        return c
    }

    var volumeStatistics: FSStatFSResult {
        let s = FSStatFSResult(fileSystemTypeName: "hfsme")
        let bs = Int(hfs.mdb.allocationBlockSize)
        s.blockSize = bs
        s.ioSize = 64 * 1024
        s.totalBlocks = UInt64(hfs.mdb.allocationBlockCount)
        s.freeBlocks = UInt64(hfs.mdb.freeBlocks)
        s.availableBlocks = 0 // read-only
        s.usedBlocks = s.totalBlocks - s.freeBlocks
        s.totalBytes = hfs.totalBytes
        s.freeBytes = hfs.freeBytes
        s.availableBytes = 0
        s.usedBytes = hfs.totalBytes - hfs.freeBytes
        s.totalFiles = UInt64(hfs.mdb.fileCount + hfs.mdb.folderCount)
        s.freeFiles = 0
        return s
    }

    @available(macOS 26.4, *)
    var requestedMountOptions: FSVolume.MountOptions { .readOnly }

    func mount(options: FSTaskOptions) async throws {}
    func unmount() async { trace("unmount") }
    func synchronize(flags: FSSyncFlags) async throws { trace("sync") }
    func reclaimItem(_ item: FSItem) async throws { trace("reclaim \((item as? HFSItem)?.entry.id ?? 0)") }

    func activate(options: FSTaskOptions) async throws -> FSItem {
        do { return HFSItem(try hfs.rootDirectory()) } catch { throw posix(error) }
    }

    func deactivate(options: FSDeactivateOptions = []) async throws { trace("deactivate") }

    // MARK: Lookup and attributes

    func lookupItem(named name: FSFileName, inDirectory directory: FSItem) async throws -> (FSItem, FSFileName) {
        let dir = try item(directory)
        guard let s = name.string else { throw fs_errorForPOSIXError(ENOENT) }
        do {
            guard let e = try hfs.lookup(s, in: dir.id) else { throw fs_errorForPOSIXError(ENOENT) }
            return (HFSItem(e), FSFileName(string: e.posixName))
        } catch let e as HFSError { throw posix(e) }
    }

    func attributes(_ request: FSItem.GetAttributesRequest, of item: FSItem) async throws -> FSItem.Attributes {
        attributes(for: try self.item(item))
    }

    func attributes(for e: CatalogEntry) -> FSItem.Attributes {
        let a = FSItem.Attributes()
        a.type = e.isDirectory ? .directory : .file
        a.mode = UInt32(e.isDirectory ? S_IFDIR | 0o555 : S_IFREG | 0o444)
        a.linkCount = e.isDirectory ? 2 : 1
        a.uid = 99 // _unknown: shown as the person viewing the volume
        a.gid = 99
        var flags: Int32 = 0
        if e.finderInfo[8] & 0x40 != 0 { flags |= UF_HIDDEN } // kIsInvisible
        if e.isLocked { flags |= UF_IMMUTABLE }
        a.flags = UInt32(flags)
        let size = UInt64(e.dataFork.logicalSize)
        a.size = e.isDirectory ? UInt64(e.valence) * 32 : size
        a.allocSize = e.isDirectory ? 0 : UInt64(e.dataFork.physicalSize) + UInt64(e.resourceFork.physicalSize)
        a.fileID = FSItem.Identifier(rawValue: UInt64(e.id)) ?? .invalid
        a.parentID = FSItem.Identifier(rawValue: UInt64(e.parentID)) ?? .invalid
        let m = timespec(e.modifyDate)
        a.modifyTime = m
        a.changeTime = m
        a.accessTime = m
        a.birthTime = timespec(e.createDate)
        a.backupTime = timespec(e.backupDate)
        a.supportsLimitedXAttrs = true
        return a
    }

    private func timespec(_ t: UInt32) -> Darwin.timespec {
        Darwin.timespec(tv_sec: Int(MacRoman.date(t).timeIntervalSince1970), tv_nsec: 0)
    }

    func enumerateDirectory(_ directory: FSItem, startingAt cookie: FSDirectoryCookie, verifier: FSDirectoryVerifier,
                            attributes wanted: FSItem.GetAttributesRequest?, packer: FSDirectoryEntryPacker) async throws -> FSDirectoryVerifier {
        let dir = try item(directory)
        let children: [CatalogEntry]
        do { children = try hfs.contents(ofDirectory: dir.id) } catch { throw posix(error) }
        // Cookies: 0 = start, then 1-based position in the combined list (".", ".." first when no attributes wanted).
        var list: [(name: String, type: FSItem.ItemType, id: UInt32, entry: CatalogEntry?)] = []
        if wanted == nil {
            list.append((".", .directory, dir.id, nil))
            list.append(("..", .directory, dir.id == HFSVolume.rootID ? dir.id : dir.parentID, nil))
        }
        list += children.map { ($0.posixName, $0.isDirectory ? .directory : .file, $0.id, $0) }
        let start = Int(cookie.rawValue)
        guard start <= list.count else { throw fs_errorForPOSIXError(Int32(FSError.Code.invalidDirectoryCookie.rawValue)) }
        for i in start ..< list.count {
            let x = list[i]
            let attrs = wanted != nil ? x.entry.map { attributes(for: $0) } : nil
            let id = FSItem.Identifier(rawValue: UInt64(x.id)) ?? .invalid
            if !packer.packEntry(name: FSFileName(string: x.name), itemType: x.type, itemID: id,
                                 nextCookie: FSDirectoryCookie(rawValue: UInt64(i + 1)), attributes: attrs) {
                break
            }
        }
        return FSDirectoryVerifier(rawValue: 1) // read-only: contents never change
    }

    // MARK: Data

    func read(from item: FSItem, at offset: off_t, length: Int, into buffer: FSMutableFileDataBuffer) async throws -> Int {
        let e = try self.item(item)
        guard offset >= 0 else { throw fs_errorForPOSIXError(EINVAL) }
        do {
            let d = try hfs.dataFork(of: e).read(at: UInt64(offset), count: min(length, buffer.length))
            buffer.withUnsafeMutableBytes { dst in d.copyBytes(to: dst) }
            return d.count
        } catch { throw posix(error) }
    }

    // MARK: Extended attributes (Finder info and resource fork)

    /// Classic icons are served as an icns custom icon, since modern Finder can't read ICN#/icl8 or the Desktop DB.
    private func xattrNames(_ e: CatalogEntry) -> [String] {
        let icon = icons.icns(for: e) != nil
        var names: [String] = []
        if icon || e.finderInfo.contains(where: { $0 != 0 }) { names.append(Self.finderInfoName) }
        if !e.isDirectory && (icon || e.resourceFork.logicalSize > 0) { names.append(Self.resourceForkName) }
        return names
    }

    func supportedXattrNames(for item: FSItem) -> [FSFileName] {
        [Self.finderInfoName, Self.resourceForkName].map { FSFileName(string: $0) }
    }

    func xattrs(of item: FSItem) async throws -> [FSFileName] {
        xattrNames(try self.item(item)).map { FSFileName(string: $0) }
    }

    func xattr(named name: FSFileName, of item: FSItem) async throws -> Data {
        let e = try self.item(item)
        trace("getxattr start \(e.id) \(name.string ?? "")")
        defer { trace("getxattr end \(e.id)") }
        guard let n = name.string, xattrNames(e).contains(n) else { throw fs_errorForPOSIXError(ENOATTR) }
        let icon = icons.icns(for: e)
        if n == Self.finderInfoName {
            var info = e.finderInfo
            for i in 10 ..< 16 { info[i] = 0 } // icon position and window, only meaningful on the original volume
            if icon != nil { info[8] |= 0x04 } // kHasCustomIcon
            return Data(info)
        }
        do {
            guard let icon else { return try hfs.resourceFork(of: e).readAll() }
            let key = NSNumber(value: e.id)
            if let cached = forksWithIcons.object(forKey: key) { return cached as Data }
            let fork = try icons.resourceFork(of: e, adding: icon)
            forksWithIcons.setObject(fork as NSData, forKey: key, cost: fork.count)
            return fork
        } catch { throw posix(error) }
    }

    // MARK: Writes (read-only volume)

    func setXattr(named name: FSFileName, to value: Data?, on item: FSItem, policy: FSVolume.SetXattrPolicy) async throws { throw Self.readOnly }
    func setAttributes(_ newAttributes: FSItem.SetAttributesRequest, on item: FSItem) async throws -> FSItem.Attributes { throw Self.readOnly }
    func createItem(named name: FSFileName, type: FSItem.ItemType, inDirectory directory: FSItem, attributes newAttributes: FSItem.SetAttributesRequest) async throws -> (FSItem, FSFileName) { throw Self.readOnly }
    func createSymbolicLink(named name: FSFileName, inDirectory directory: FSItem, attributes newAttributes: FSItem.SetAttributesRequest, linkContents contents: FSFileName) async throws -> (FSItem, FSFileName) { throw Self.readOnly }
    func createLink(to item: FSItem, named name: FSFileName, inDirectory directory: FSItem) async throws -> FSFileName { throw Self.readOnly }
    func renameItem(_ item: FSItem, inDirectory sourceDirectory: FSItem, named sourceName: FSFileName, to destinationName: FSFileName, inDirectory destinationDirectory: FSItem, overItem: FSItem?) async throws -> FSFileName { throw Self.readOnly }
    func removeItem(_ item: FSItem, named name: FSFileName, fromDirectory directory: FSItem) async throws { throw Self.readOnly }
    func readSymbolicLink(_ item: FSItem) async throws -> FSFileName { throw fs_errorForPOSIXError(EINVAL) }
    func write(contents: Data, to item: FSItem, at offset: off_t) async throws -> Int { throw Self.readOnly }
}

func trace(_ s: String) {
    let line = "\(String(format: "%.3f", Date().timeIntervalSince1970)) \(Thread.current.description.prefix(40)) \(s)\n"
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("trace.log")
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
    else { try? line.write(to: url, atomically: false, encoding: .utf8) }
}
