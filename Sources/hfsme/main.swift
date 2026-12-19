import Foundation
import HFSCore

let usage = """
usage: hfsme info    <image|/dev/rdiskN>
       hfsme ls      <image> [path] [-R]
       hfsme cat     <image> <path> [--rsrc]
       hfsme extract <image> <path> <destination>
       hfsme icon    <image> <path> <output.icns>

Paths use "/" between folders; a "/" inside an HFS name is written ":".
extract copies folders recursively and keeps resource forks and Finder info.
"""

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write((msg + "\n").data(using: .utf8)!)
    exit(1)
}

func open(_ path: String) throws -> HFSVolume {
    let dev = try BlockDevice(path: path)
    let locations = try ContainerScanner.scan(dev)
    guard let loc = locations.first(where: { $0.kind == .hfs }) else {
        if let other = locations.first { throw HFSError.notHFS("found \(other); macOS mounts HFS+ itself") }
        throw HFSError.notHFS(path)
    }
    return try HFSVolume(device: dev, location: loc)
}

let dateFormat: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm"
    return f
}()

func line(_ e: CatalogEntry) -> String {
    let date = dateFormat.string(from: MacRoman.date(e.modifyDate))
    if e.isDirectory {
        return "d  ----  ----  \(String(repeating: " ", count: 10)) \(String(repeating: " ", count: 10))  \(date)  \(e.posixName)/"
    }
    let pad = { (s: String) in s.count >= 10 ? s : String(repeating: " ", count: 10 - s.count) + s }
    return "-  \(e.fileType)  \(e.creator)  \(pad(String(e.dataFork.logicalSize))) \(pad(String(e.resourceFork.logicalSize)))  \(date)  \(e.posixName)"
}

func list(_ vol: HFSVolume, _ dir: CatalogEntry, prefix: String, recursive: Bool) throws {
    for e in try vol.contents(ofDirectory: dir.id) {
        print(line(e).replacingOccurrences(of: e.posixName, with: prefix + e.posixName))
        if recursive && e.isDirectory { try list(vol, e, prefix: prefix + e.posixName + "/", recursive: true) }
    }
}

func extract(_ vol: HFSVolume, _ e: CatalogEntry, to dest: URL) throws {
    let fm = FileManager.default
    if e.isDirectory {
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for child in try vol.contents(ofDirectory: e.id) {
            try extract(vol, child, to: dest.appendingPathComponent(child.posixName))
        }
    } else {
        try vol.dataFork(of: e).readAll().write(to: dest)
        let rsrc = try vol.resourceFork(of: e).readAll()
        if !rsrc.isEmpty { try setXattr(dest, "com.apple.ResourceFork", rsrc) }
    }
    var info = e.finderInfo
    if e.isDirectory { for i in 0 ..< 8 { info[i] = 0 } } // window rectangle
    for i in 10 ..< 16 { info[i] = 0 } // icon position and folder, meaningless outside the original volume
    if info.contains(where: { $0 != 0 }) { try setXattr(dest, "com.apple.FinderInfo", Data(info)) }
    try fm.setAttributes([.creationDate: MacRoman.date(e.createDate), .modificationDate: MacRoman.date(e.modifyDate)], ofItemAtPath: dest.path)
}

func setXattr(_ url: URL, _ name: String, _ value: Data) throws {
    let rc = value.withUnsafeBytes { setxattr(url.path, name, $0.baseAddress, $0.count, 0, 0) }
    if rc != 0 { throw HFSError.io("\(url.path): setxattr \(name): \(String(cString: strerror(errno)))") }
}

var args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else { fail(usage) }
let cmd = args.removeFirst()
let image = args.removeFirst()
let flags = Set(args.filter { $0.hasPrefix("-") })
let rest = args.filter { !$0.hasPrefix("-") }

do {
    switch cmd {
    case "info":
        let dev = try BlockDevice(path: image)
        let locations = try ContainerScanner.scan(dev)
        if locations.isEmpty { fail("no HFS volume found in \(image)") }
        for loc in locations {
            print(loc)
            guard loc.kind == .hfs else { continue }
            let v = try HFSVolume(device: dev, location: loc)
            print("  name:        \(v.name)")
            print("  created:     \(dateFormat.string(from: MacRoman.date(v.mdb.createDate)))")
            print("  modified:    \(dateFormat.string(from: MacRoman.date(v.mdb.modifyDate)))")
            print("  block size:  \(v.mdb.allocationBlockSize) × \(v.mdb.allocationBlockCount) blocks")
            print("  size:        \(v.totalBytes) bytes, \(v.freeBytes) free")
            print("  files:       \(v.mdb.fileCount), folders: \(v.mdb.folderCount)")
            print("  locked:      \(v.mdb.attributes & 0x8080 != 0 ? "yes" : "no")")
        }
    case "ls":
        let vol = try open(image)
        let e = try vol.entry(path: rest.first ?? "/")
        if e.isDirectory {
            try list(vol, e, prefix: "", recursive: flags.contains("-R"))
        } else {
            print(line(e))
        }
    case "cat":
        guard let path = rest.first else { fail(usage) }
        let vol = try open(image)
        let e = try vol.entry(path: path)
        if e.isDirectory { throw HFSError.io("\(path) is a folder") }
        let fork = flags.contains("--rsrc") ? try vol.resourceFork(of: e) : try vol.dataFork(of: e)
        FileHandle.standardOutput.write(try fork.readAll())
    case "extract":
        guard rest.count == 2 else { fail(usage) }
        let vol = try open(image)
        let e = try vol.entry(path: rest[0])
        try extract(vol, e, to: URL(fileURLWithPath: rest[1]))
    case "icon":
        guard rest.count == 2 else { fail(usage) }
        let vol = try open(image)
        let e = try vol.entry(path: rest[0])
        guard let icns = IconSynthesizer(volume: vol).icns(for: e) else { fail("\(rest[0]): no classic icon, or its resource fork is too large for Finder to read one") }
        try icns.write(to: URL(fileURLWithPath: rest[1]))
    default:
        fail(usage)
    }
} catch {
    fail("hfsme: \(error)")
}
