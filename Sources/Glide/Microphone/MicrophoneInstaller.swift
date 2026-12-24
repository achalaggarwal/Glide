import CryptoKit
import Foundation

/// The installer replaces /Applications/Glide.app with its pinned client.
/// Only use the package sealed into this download, never an adjacent file.
struct MicrophoneInstaller {
    let source: URL
    let digest: String

    static var bundled: Self? {
        guard let source = Bundle.main.url(forResource: "Glide", withExtension: "pkg"),
              let digest = Bundle.main.object(forInfoDictionaryKey: "GlideInstallerSHA256") as? String
        else { return nil }
        return Self(source: source, digest: digest)
    }

    // Stage outside the bundle before handing control to macOS Installer.
    // Copying the file also preserves any download quarantine metadata.
    func stage() throws -> URL {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("Glide-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        do {
            let package = folder.appendingPathComponent("Glide.pkg")
            try manager.copyItem(at: source, to: package)
            let attributes = try manager.attributesOfItem(atPath: package.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let bytes = try Data(contentsOf: package, options: .mappedIfSafe)
            guard !bytes.isEmpty,
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == digest
            else { throw CocoaError(.fileReadCorruptFile) }
            return package
        } catch {
            try? manager.removeItem(at: folder)
            throw error
        }
    }
}

enum MicrophoneSetupStep: Equatable {
    case getTools, install, repair, waitForInput, ready

    init(packetLogger: Bool, matchingHelper: Bool, driverInstalled: Bool, input: Bool, bundled: Bool) {
        if !packetLogger { self = .getTools }
        else if !matchingHelper || !driverInstalled { self = bundled ? .install : .repair }
        else { self = input ? .ready : .waitForInput }
    }
}
