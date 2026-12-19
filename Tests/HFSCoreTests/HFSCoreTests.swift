import Foundation
import Testing
@testable import HFSCore

/// Fixtures come from scripts/make-fixtures.sh (hfsutils).
func fixture(_ name: String) throws -> BlockDevice {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return try BlockDevice(path: url.path)
}

func volume(_ name: String) throws -> HFSVolume {
    let dev = try fixture(name)
    let loc = try #require(try ContainerScanner.scan(dev).first)
    return try HFSVolume(device: dev, location: loc)
}

let bigFile = Data((0 ..< 300_000).map { UInt8(truncatingIfNeeded: $0 * 31 + $0 / 256) })

@Suite struct ContainerTests {
    @Test func raw() throws {
        let locs = try ContainerScanner.scan(try fixture("raw.img"))
        #expect(locs.map(\.offset) == [0])
        #expect(locs.first?.kind == .hfs)
    }

    @Test func diskCopy42() throws {
        let locs = try ContainerScanner.scan(try fixture("dc42.img"))
        #expect(locs.map(\.offset) == [84])
        #expect(locs.first?.container == "DiskCopy 4.2")
    }

    @Test func applePartitionMap2048() throws {
        let locs = try ContainerScanner.scan(try fixture("cd.iso"))
        #expect(locs.map(\.offset) == [16 * 2048])
        #expect(locs.first?.container.contains("\"MacOS\"") == true)
    }

    @Test func notHFS() throws {
        let dev = BlockDevice(reader: DataSectorReader(Data(count: 64 * 1024)))
        #expect(try ContainerScanner.scan(dev).isEmpty)
    }
}

@Suite struct VolumeTests {
    @Test(arguments: ["raw.img", "dc42.img", "cd.iso"])
    func everyContainerReadsTheSameVolume(_ image: String) throws {
        let v = try volume(image)
        #expect(v.name == "Test Disk")
        #expect(try v.dataFork(of: try v.entry(path: "/Big File")).readAll() == bigFile)
    }

    @Test func listing() throws {
        let v = try volume("raw.img")
        let names = try v.contents(ofDirectory: HFSVolume.rootID).map(\.posixName)
        #expect(names.contains("Read Me"))
        #expect(names.contains("System Folder"))
        #expect(names.contains("Café ƒ™"))
        #expect(names.contains("A:B"))
        #expect(names.sorted() == ["A:B", "Big File", "Café ƒ™", "Filler", "Read Me", "Resourceful", "System Folder"])
    }

    @Test func catalogHasIndexNodes() throws {
        let v = try volume("raw.img")
        // Make sure lookups really descend through index nodes, not just a single leaf.
        let ct = try Fork(volume: v, info: ForkInfo(logicalSize: v.mdb.catalogFileSize, physicalSize: v.mdb.catalogFileSize, extents: v.mdb.catalogFileExtents), fileID: 4, isResource: false)
        #expect(try BTree(fork: ct).depth >= 2)
    }

    @Test func fragmentedFileUsesOverflowExtents() throws {
        let v = try volume("raw.img")
        let e = try v.entry(path: "/Big File")
        #expect(v.overflow.keys.contains { $0.fileID == e.id && !$0.resource })
        let fork = try v.dataFork(of: e)
        #expect(fork.runs.count > 3)
        // Reads that straddle extent boundaries.
        let bs = Int(v.mdb.allocationBlockSize)
        for start in [0, bs - 3, 5 * bs - 1, 299_990] {
            let n = min(10_000, 300_000 - start)
            #expect(try fork.read(at: UInt64(start), count: n) == bigFile[start ..< start + n])
        }
        #expect(try fork.read(at: 299_999, count: 100).count == 1)
        #expect(try fork.read(at: 300_000, count: 100).isEmpty)
    }

    @Test func typeCreatorAndText() throws {
        let v = try volume("raw.img")
        let e = try v.entry(path: "/read me") // case-insensitive
        #expect(e.fileType == "TEXT")
        #expect(e.creator == "ttxt")
        #expect(try v.dataFork(of: e).readAll() == Data("Hello, HFS!\r".utf8))
    }

    @Test func resourceFork() throws {
        let v = try volume("raw.img")
        let e = try v.entry(path: "/Resourceful")
        #expect(e.fileType == "APPL")
        #expect(e.creator == "RSED")
        #expect(try v.dataFork(of: e).readAll() == Data("DATAFORK".utf8))
        #expect(try v.resourceFork(of: e).readAll() == Data((0 ..< 300).map { UInt8(truncatingIfNeeded: $0 * 7) }))
    }

    @Test func nestedPathsAndIDs() throws {
        let v = try volume("cd.iso")
        let e = try v.entry(path: "/System Folder/Extensions/Deep File")
        #expect(try v.dataFork(of: e).readAll() == Data("deep".utf8))
        let byID = try v.entry(id: e.id)
        #expect(byID.name == "Deep File")
        let parent = try v.entry(id: byID.parentID)
        #expect(parent.name == "Extensions")
        #expect(parent.valence == 1)
        #expect(try v.rootDirectory().name == "Test Disk")
        #expect(try v.entry(path: "/A:B").name == "A/B")
    }

    @Test func missing() throws {
        let v = try volume("raw.img")
        #expect(throws: HFSError.notFound("/Nope")) { try v.entry(path: "/Nope") }
        #expect(throws: HFSError.notADirectory("Read Me")) { try v.entry(path: "/Read Me/x") }
    }
}
