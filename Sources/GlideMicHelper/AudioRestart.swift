import Darwin
import Foundation
import GlideMicIPC
import Security

/// Shared by all XPC sessions on the serial capture queue. Device discovery
/// stays in the user process so the root helper never loads HAL plug-ins.
struct AudioRestart {
    let trustedDriver: () -> Bool
    let diagnosticsIdle: () -> Bool
    let execute: (Process) -> Bool
    private(set) var attempted = false

    mutating func request(captureActive: Bool, authorized: () -> Bool) -> Bool {
        guard !attempted, !captureActive, authorized(), trustedDriver(), diagnosticsIdle(),
              authorized() else { return false }
        // Consume this attempt even if the command fails. No automatic retries.
        attempted = true
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = ["-TERM", "-u", "_coreaudiod", "coreaudiod"]
        task.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        task.currentDirectoryURL = URL(fileURLWithPath: "/")
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        return execute(task)
    }

    static let system = AudioRestart(
        trustedDriver: validDriver,
        diagnosticsIdle: { MeterDiagnostics.system.read()?.isEmpty == true },
        execute: { task in
            do { try task.run() } catch { return false }
            task.waitUntilExit()
            return task.terminationReason == .exit && task.terminationStatus == 0
        }
    )

    private static func validDriver() -> Bool {
        let driver = MicrophoneIPC.driver
        let contents = driver + "/Contents"
        let folders = ["/Library", "/Library/Audio", "/Library/Audio/Plug-Ins",
                       "/Library/Audio/Plug-Ins/HAL", driver, contents,
                       contents + "/MacOS", contents + "/_CodeSignature"]
        let files = [contents + "/Info.plist", contents + "/MacOS/GlideMicrophone",
                     contents + "/_CodeSignature/CodeResources"]
        guard folders.allSatisfy({ protectedPath($0, directory: true) }),
              files.allSatisfy({ protectedPath($0, directory: false) }) else { return false }
        let url = URL(fileURLWithPath: driver, isDirectory: true)
        let rule = "identifier \"local.glide.remote.GlideMicrophone.driver\""
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags.union(.noNetworkAccess), requirement) == errSecSuccess
    }

    // Apply the same ownership and link rules as the privileged installer.
    private static func protectedPath(_ path: String, directory: Bool) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == 0, info.st_gid == 0,
              info.st_mode & S_IFMT == (directory ? S_IFDIR : S_IFREG),
              directory || info.st_nlink == 1, info.st_mode & 0o022 == 0 else { return false }
        guard let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_get_entry(acl, 0, &entry) != 0
    }
}
