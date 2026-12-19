import AppKit
import DiskArbitration
import SwiftUI

/// Menu bar app: lists mounted HFS volumes, ejects them, and points to where the file system extension is turned on.
/// Mounting itself is done by the extension, which macOS runs whether or not this app is open.
@main
struct HFSitApp: App {
    @StateObject private var volumes = MountedVolumes()

    var body: some Scene {
        MenuBarExtra {
            if volumes.urls.isEmpty {
                Text("No HFS disks mounted")
            } else {
                Section("Mounted") {
                    ForEach(volumes.urls, id: \.self) { url in
                        Menu(url.lastPathComponent) {
                            Button("Open in Finder") { NSWorkspace.shared.open(url) }
                            Button("Eject") { volumes.eject(url) }
                        }
                    }
                }
            }
            Divider()
            Button("Turn On the HFSit Extension…") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
            }
            Text("System Settings › General › Login Items & Extensions › File System Extensions")
            Divider()
            Button("Quit HFSit") { NSApp.terminate(nil) }.keyboardShortcut("q")
        } label: {
            Image("MenuBarIcon")
        }
    }
}

@MainActor
final class MountedVolumes: ObservableObject {
    /// The extension's file system type name, as shown by `mount`.
    static let fsType = "hfsme"

    @Published private(set) var urls: [URL] = []

    init() {
        refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func refresh() {
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        urls = mounted.filter { url in
            var s = statfs()
            guard statfs(url.path, &s) == 0 else { return false }
            let type = withUnsafeBytes(of: &s.f_fstypename) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            return type == Self.fsType
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Unmounts every volume on the disc or image, then ejects it, like Finder's eject button.
    func eject(_ url: URL) {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let whole = DADiskCopyWholeDisk(disk) else {
            Self.report("“\(url.lastPathComponent)” couldn’t be ejected.", "The disk is no longer available.")
            return
        }
        DASessionSetDispatchQueue(session, .main)
        let job = Unmanaged.passRetained(EjectJob(name: url.lastPathComponent, session: session)).toOpaque()
        DADiskUnmount(whole, DADiskUnmountOptions(kDADiskUnmountOptionWhole), { disk, dissenter, ctx in
            if let dissenter {
                let job = Unmanaged<EjectJob>.fromOpaque(ctx!).takeRetainedValue()
                MountedVolumes.report("“\(job.name)” couldn’t be ejected.", MountedVolumes.text(dissenter))
                return
            }
            DADiskEject(disk, DADiskEjectOptions(kDADiskEjectOptionDefault), { _, dissenter, ctx in
                let job = Unmanaged<EjectJob>.fromOpaque(ctx!).takeRetainedValue()
                // Disk images can't be ejected once unmounted; that's fine.
                if let dissenter, DADissenterGetStatus(dissenter) != kDAReturnUnsupported {
                    MountedVolumes.report("“\(job.name)” was unmounted but couldn’t be ejected.", MountedVolumes.text(dissenter))
                }
            }, ctx)
        }, job)
    }

    nonisolated static func text(_ dissenter: DADissenter) -> String {
        if let s = DADissenterGetStatusString(dissenter) as String? { return s }
        let status = DADissenterGetStatus(dissenter)
        return status == kDAReturnBusy ? "A file on it is in use." : "Error \(String(format: "0x%08X", status))."
    }

    nonisolated static func report(_ message: String, _ info: String) {
        MainActor.assumeIsolated {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = message
            alert.informativeText = info
            alert.runModal()
        }
    }
}

/// Keeps the Disk Arbitration session alive until the eject finishes.
final class EjectJob {
    let name: String
    let session: DASession
    init(name: String, session: DASession) { self.name = name; self.session = session }
}
