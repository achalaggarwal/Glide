import CryptoKit
import Darwin
import Foundation
import GlideMicIPC
import Security

/// The downloaded app seals setup and removal. The installed app seals
/// removal and can reuse only the matching, administrator-installed package.
struct MicrophoneInstaller {
    enum Action {
        case install, uninstall

        var name: String { self == .install ? "Glide" : "Uninstall Glide Microphone" }
        var key: String { self == .install ? "GlideInstallerSHA256" : "GlideUninstallerSHA256" }
    }

    let source: URL
    let digest: String
    let action: Action

    init(source: URL, digest: String, action: Action = .install) {
        self.source = source
        self.digest = digest
        self.action = action
    }

    static var bundled: Self? { resource(.install) }
    static var uninstaller: Self? { resource(.uninstall) }
    static var installer: Self? { bundled ?? cached }

    private static func resource(_ action: Action) -> Self? {
        guard let source = Bundle.main.url(forResource: action.name, withExtension: "pkg"),
              let digest = Bundle.main.object(forInfoDictionaryKey: action.key) as? String
        else { return nil }
        return Self(source: source, digest: digest, action: action)
    }

    // Installer can replace the bundle while this process is still running.
    // Validate the running slice before using its CDHash for setup or repair.
    static let clientHash: String? = {
        var running: SecCode?
        var code: SecStaticCode?
        var details: CFDictionary?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCheckValidity(running, .noNetworkAccess, nil) == errSecSuccess,
              SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, [], &details) == errSecSuccess,
              let hash = (details as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }()

    static func validatedDigest(_ manifest: Data, clientHash: String) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: manifest, format: nil) as? [String: Any],
              let pins = plist["ClientHashes"] as? [String],
              MicrophoneIPC.clientRequirement(for: pins) != nil, pins.contains(clientHash),
              let digest = plist["SHA256"] as? String, digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return digest
    }

    private static var cached: Self? {
        guard Bundle.main.bundleURL.path == "/Applications/Glide.app", let clientHash else { return nil }
        let base = "/Library/Application Support/Glide"
        let folder = base + "/Microphone"
        let manifest = folder + "/Info.plist"
        let package = folder + "/Glide.pkg"
        for path in ["/Library", "/Library/Application Support", base, folder] {
            guard protectedPath(path, directory: true) else { return nil }
        }
        guard protectedPath(manifest, directory: false), protectedPath(package, directory: false),
              let data = FileManager.default.contents(atPath: manifest),
              let digest = validatedDigest(data, clientHash: clientHash) else { return nil }
        return Self(source: URL(fileURLWithPath: package), digest: digest)
    }

    private static func protectedPath(_ path: String, directory: Bool) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0,
              info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              directory || info.st_nlink == 1 else { return false }
        guard let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_get_entry(acl, Int32(ACL_FIRST_ENTRY.rawValue), &entry) != 0
    }

    // Stage outside the bundle before handing control to macOS Installer.
    // Copying the file also preserves any download quarantine metadata.
    func stage() throws -> URL {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("Glide-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        do {
            let package = folder.appendingPathComponent(action.name + ".pkg")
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
