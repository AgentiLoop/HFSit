import SwiftUI

@main
struct HFSmeApp: App {
    var body: some Scene {
        WindowGroup {
            VStack(alignment: .leading, spacing: 14) {
                Text("HFSme").font(.largeTitle.bold())
                Text("Mounts classic Mac OS Standard (HFS) discs and disk images read-only in Finder.")
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Open System Settings › General › Login Items & Extensions.")
                    Text("2. Under File System Extensions, turn on HFSme.")
                    Text("3. Insert an HFS CD, or double-click an HFS .img/.iso file.")
                }
                .font(.callout)
                Button("Open Login Items & Extensions") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
                }
            }
            .padding(24)
            .frame(width: 460)
        }
        .windowResizability(.contentSize)
    }
}
