import ExtensionFoundation
import FSKit
import Foundation

@main
struct HFSitExtension: UnaryFileSystemExtension {
    var fileSystem: HFSitFileSystem { HFSitFileSystem() }
}
