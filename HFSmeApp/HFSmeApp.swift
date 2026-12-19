import AppKit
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

    func eject(_ url: URL) {
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: url)
        } catch {
            NSApp.activate()
            let alert = NSAlert(error: error)
            alert.messageText = "“\(url.lastPathComponent)” couldn’t be ejected."
            alert.runModal()
        }
        refresh()
    }
}
