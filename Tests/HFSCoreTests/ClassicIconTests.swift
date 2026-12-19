import Foundation
import Testing
@testable import HFSCore

struct ClassicIconTests {
    /// A 32×32 ICN# with a filled square mask and a checkerboard icon, plus a 16×16 ics#.
    static func family() throws -> Data {
        let icon = Data((0 ..< 128).map { $0 / 4 % 2 == 0 ? 0xAA : 0x55 }), mask = Data(repeating: 0xFF, count: 128)
        let small = Data(repeating: 0xF0, count: 32) + Data(repeating: 0xFF, count: 32)
        let fork = try ResourceFile(data: ResourceFile.empty).adding("ICN#", id: ClassicIcon.customIconID, data: icon + mask)
        return try ResourceFile(data: fork).adding("ics#", id: ClassicIcon.customIconID, data: small)
    }

    @Test func addingKeepsExistingResources() throws {
        let fork = try Self.family()
        let rf = try ResourceFile(data: try ResourceFile(data: fork).adding("icns", id: 1, data: Data("hello".utf8)))
        #expect(rf.refs.count == 3)
        #expect(try rf.data("ICN#", ClassicIcon.customIconID)?.count == 256)
        #expect(try rf.data("ics#", ClassicIcon.customIconID)?.count == 64)
        #expect(try rf.data("icns", 1) == Data("hello".utf8))
        // Existing data is untouched: the new fork starts with the old data section.
        let old = try ResourceFile(data: fork)
        #expect(rf.dataOffset == old.dataOffset)
    }

    @Test func icnsFromICNHash() throws {
        let icons = try #require(try ClassicIcon.icns(from: ResourceFile(data: Self.family()), id: ClassicIcon.customIconID))
        #expect(icons.full.prefix(4) == Data("icns".utf8))
        #expect(icons.full.be32(4) == UInt32(icons.full.count))
        #expect(icons.compact.count < icons.full.count)
        let px = try #require(try ClassicIcon.pixels(ResourceFile(data: Self.family()), ClassicIcon.customIconID, size: 32, mono: "ICN#", c8: "icl8", c4: "icl4"))
        #expect(Array(px.rgba[0 ..< 8]) == [0, 0, 0, 255, 255, 255, 255, 255]) // 0xAA: black, white
    }

    @Test func palettes() {
        #expect(ClassicIcon.palette8.count == 256)
        #expect(ClassicIcon.palette8[0] == 0xFFFFFF && ClassicIcon.palette8[255] == 0)
        #expect(ClassicIcon.palette8[215] == 0xEE0000)
    }
}
