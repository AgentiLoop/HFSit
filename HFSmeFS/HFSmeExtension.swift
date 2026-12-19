import ExtensionFoundation
import FSKit
import Foundation

@main
struct HFSmeExtension: UnaryFileSystemExtension {
    var fileSystem: HFSmeFileSystem { HFSmeFileSystem() }
}
