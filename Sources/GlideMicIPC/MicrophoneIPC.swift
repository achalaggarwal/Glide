import Foundation

public enum MicrophoneIPC {
    public static let service = "local.glide.remote.Mic"
    public static let driver = "/Library/Audio/Plug-Ins/HAL/GlideRemoteMicrophone.driver"
    public static let directory = "/Library/PrivilegedHelperTools/" + service
    public static let logger = directory + "/Apple/Resources/packetlogger"
    public static let decoder = directory + "/Apple/Frameworks/PacketDecoder.framework"
    public static let toolLocations = [
        "/Applications/PacketLogger.app/Contents",
        "/Volumes/Additional Tools/Hardware/PacketLogger.app/Contents"
    ]

    /// The installer pins both signed slices of the same universal app.
    public static func clientRequirement(for hashes: [String]) -> String? {
        guard hashes.count == 2, hashes[0] != hashes[1],
              hashes.allSatisfy({ hash in
                  hash.utf8.count == 40 && hash.allSatisfy { $0.isASCII && $0.isHexDigit && !$0.isUppercase }
              }) else { return nil }
        return hashes.map { "cdhash H\"\($0)\"" }.joined(separator: " or ")
    }

    /// Both the confirmed meter and opt-in virtual input use live diagnostics.
    public static func usesLiveDiagnostics(meter: Bool) -> Bool {
        return true
    }
}

/// One XPC connection per physical press. The caller cannot supply commands,
/// paths, device identifiers or arbitrary packet filters.
@objc public protocol MicrophoneRequest {
    func begin()
    /// A confirmed meter hold. Virtual input always uses begin().
    func beginMeterTest()
    func renew()
    func end()
}

@objc public protocol MicrophoneEvents {
    func prepared()
    func pending(_ reason: String)
    func speech(_ frame: Data)
    func released()
    func failed(_ message: String)
}
