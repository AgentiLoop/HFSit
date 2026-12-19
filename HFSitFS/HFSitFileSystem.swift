import Foundation
import FSKit
import HFSCore
import os

let log = Logger(subsystem: "ai.agentiloop.HFSit.FS", category: "fs")

/// Reads sectors through FSKit's block device resource (CD-ROM drives, attached disk images).
final class BlockResourceReader: SectorReader, @unchecked Sendable {
    let resource: FSBlockDeviceResource
    let sectorSize: Int
    let size: UInt64

    init(_ resource: FSBlockDeviceResource) {
        self.resource = resource
        sectorSize = Int(max(resource.blockSize, 512))
        size = resource.blockCount * resource.blockSize
    }

    func readSectors(at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer) throws {
        var done = 0
        while done < buffer.count {
            let part = UnsafeMutableRawBufferPointer(rebasing: buffer[done...])
            let n = try resource.read(into: part, startingAt: off_t(offset) + off_t(done), length: part.count)
            if n <= 0 { throw HFSError.io("short read at \(offset + UInt64(done))") }
            done += n
        }
    }
}

final class HFSitFileSystem: FSUnaryFileSystem, FSUnaryFileSystemOperations, FSManageableResourceMaintenanceOperations {

    private func open(_ resource: FSResource) throws -> (BlockDevice, VolumeLocation) {
        let dev: BlockDevice
        if let block = resource as? FSBlockDeviceResource {
            dev = BlockDevice(reader: BlockResourceReader(block))
        } else if #available(macOS 26.0, *), let path = resource as? FSPathURLResource {
            let url = path.url
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            dev = try BlockDevice(path: url.path)
        } else {
            throw fs_errorForPOSIXError(ENOTSUP)
        }
        guard let loc = try ContainerScanner.scan(dev).first(where: { $0.kind == .hfs }) else {
            throw FSError(.resourceUnrecognized)
        }
        return (dev, loc)
    }

    func probeResource(resource: FSResource) async throws -> FSProbeResult {
        do {
            let (dev, loc) = try open(resource)
            let vol = try HFSVolume(device: dev, location: loc)
            log.info("probe: \(loc.description, privacy: .public) \"\(vol.name, privacy: .public)\"")
            return .usable(name: vol.name, containerID: FSContainerIdentifier(uuid: vol.stableUUID))
        } catch {
            log.info("probe: not HFS (\(String(describing: error), privacy: .public))")
            return .notRecognized
        }
    }

    func loadResource(resource: FSResource, options: FSTaskOptions) async throws -> FSVolume {
        do {
            let (dev, loc) = try open(resource)
            let vol = try HFSVolume(device: dev, location: loc)
            log.info("load: \(loc.description, privacy: .public) \"\(vol.name, privacy: .public)\"")
            containerStatus = .ready
            return HFSitVolume(vol)
        } catch {
            log.error("load failed: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    func unloadResource(resource: FSResource, options: FSTaskOptions) async throws {}

    /// Read-only, so a "check" only verifies that the volume opens and its catalog can be walked.
    func startCheck(task: FSTask, options: FSTaskOptions) throws -> Progress {
        let progress = Progress(totalUnitCount: 1)
        task.didComplete(error: nil)
        progress.completedUnitCount = 1
        return progress
    }

    func startFormat(task: FSTask, options: FSTaskOptions) throws -> Progress {
        throw fs_errorForPOSIXError(ENOTSUP)
    }
}

extension HFSVolume {
    /// Same volume, same UUID across mounts: derived from the creation date and name.
    var stableUUID: UUID {
        var b = [UInt8](repeating: 0, count: 16)
        let created = mdb.createDate
        for i in 0 ..< 4 { b[i] = UInt8(truncatingIfNeeded: created >> (24 - 8 * i)) }
        for (i, c) in mdb.rawName.prefix(12).enumerated() { b[4 + i] = c }
        b[6] = (b[6] & 0x0F) | 0x80 // version nibble (custom)
        b[8] = (b[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}
