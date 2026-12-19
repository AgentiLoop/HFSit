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
    static let fsType = "hfsit"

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

    /// Unmounts every volume on the disc or image, then ejects it, like Finder's eject button. If something on it is
    /// in use, offers Force Eject, which is safe because the volume is read-only.
    func eject(_ url: URL, force: Bool = false) {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
              let whole = DADiskCopyWholeDisk(disk) else {
            Self.report("“\(url.lastPathComponent)” couldn’t be ejected.", "The disk is no longer available.")
            return
        }
        DASessionSetDispatchQueue(session, .main)
        let job = Unmanaged.passRetained(EjectJob(url: url, force: force, session: session, owner: self)).toOpaque()
        let options = kDADiskUnmountOptionWhole | (force ? kDADiskUnmountOptionForce : 0)
        DADiskUnmount(whole, DADiskUnmountOptions(options), { disk, dissenter, ctx in
            if let dissenter {
                let job = Unmanaged<EjectJob>.fromOpaque(ctx!).takeRetainedValue()
                MainActor.assumeIsolated { job.owner?.unmountFailed(job, dissenter) }
                return
            }
            DADiskEject(disk, DADiskEjectOptions(kDADiskEjectOptionDefault), { _, dissenter, ctx in
                let job = Unmanaged<EjectJob>.fromOpaque(ctx!).takeRetainedValue()
                // Disk images can't be ejected once unmounted; that's fine.
                if let dissenter, DADissenterGetStatus(dissenter) != kDAReturnUnsupported {
                    MountedVolumes.report("“\(job.url.lastPathComponent)” was unmounted but couldn’t be ejected.", MountedVolumes.text(dissenter))
                }
            }, ctx)
        }, job)
    }

    private func unmountFailed(_ job: EjectJob, _ dissenter: DADissenter) {
        let status = DADissenterGetStatus(dissenter)
        let busy = status == kDAReturnBusy || status == Self.unixError(EBUSY)
        guard busy, !job.force else {
            Self.report("“\(job.url.lastPathComponent)” couldn’t be ejected.", Self.text(dissenter))
            return
        }
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "“\(job.url.lastPathComponent)” is in use."
        alert.informativeText = "An app or Finder window is still using it. The disk is read-only, so force ejecting can’t lose any data."
        alert.addButton(withTitle: "Force Eject")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { eject(job.url, force: true) }
    }

    /// Disk Arbitration reports unmount(2) failures as unix_err(errno).
    nonisolated static func unixError(_ errno: Int32) -> DAReturn { DAReturn(0xC000) | DAReturn(errno) }

    nonisolated static func text(_ dissenter: DADissenter) -> String {
        if let s = DADissenterGetStatusString(dissenter) as String? { return s }
        let status = DADissenterGetStatus(dissenter)
        if status == kDAReturnBusy { return "A file on it is in use." }
        if status & ~0x3FFF == 0xC000 { return String(cString: strerror(Int32(status & 0x3FFF))) + "." }
        return "Error \(String(format: "0x%08X", status))."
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
    let url: URL
    let force: Bool
    let session: DASession
    weak var owner: MountedVolumes?
    init(url: URL, force: Bool, session: DASession, owner: MountedVolumes) {
        self.url = url; self.force = force; self.session = session; self.owner = owner
    }
}
