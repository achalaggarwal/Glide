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

/// Each connection handles a single press or a confirmed setup request.
/// The client cannot choose commands, processes, paths or packet filters.
@objc public protocol MicrophoneRequest {
    /// An authenticated round trip only. Never claim a hold or start diagnostics.
    func checkAccess(reply: @escaping (Bool) -> Void)
    /// True means the restart was requested. Glide must still verify the input.
    func restartAudio(reply: @escaping (Bool) -> Void)
    /// The helper validates the product and resolves the clickpad microphone
    /// itself. No address or packet is accepted from the app.
    func begin(meter: Bool, product: Int, reloadBluetooth: Bool)
    func renew()
    func end(reply: @escaping (Bool) -> Void)
}

@objc public protocol MicrophoneEvents {
    func prepared()
    func pending(_ reason: String)
    func speech(_ frame: Data)
    func released()
    func failed(_ message: String)
}
