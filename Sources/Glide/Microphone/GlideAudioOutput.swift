import AudioToolbox
import CoreAudio
import Foundation
import MicBuffer

/// One push-to-talk interval. The voice queue owns startup, write and stop.
/// Release may mute from any thread. The AU callback never enters Swift.
final class GlideAudioOutput {
    static var available: Bool { GlideHALDevice.find() != nil }

    /// Recheck discovery while the panel is visible. Listening for a change
    /// in the device list does not open an input or change the default device.
    static func deviceChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let system = AudioObjectID(kAudioObjectSystemObject)
            let devices = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            let listener: AudioObjectPropertyListenerBlock = { _, _ in continuation.yield(()) }
            var address = devices
            guard AudioObjectAddPropertyListenerBlock(system, &address, .main, listener) == noErr else {
                continuation.finish()
                return
            }
            continuation.onTermination = { _ in
                var address = devices
                AudioObjectRemovePropertyListenerBlock(system, &address, .main, listener)
            }
            continuation.yield(())
        }
    }

    private let endpoint: GlideAudioEndpoint
    private let lifetime = NSLock()
    private var buffer: OpaquePointer?

    convenience init?() {
        guard let device = GlideHALDevice.find() else { return nil }
        self.init(endpoint: device)
    }

    init?(endpoint: GlideAudioEndpoint) {
        guard let buffer = GlideMicBufferCreate() else { return nil }
        self.endpoint = endpoint
        self.buffer = buffer
        guard endpoint.start(buffer), endpoint.setGate(open: true) else {
            stop()
            return nil
        }
    }

    func write(_ samples: [Int16]) {
        guard let buffer else { return }
        samples.withUnsafeBufferPointer {
            // Drop a whole packet on overrun. Never block the remote input queue.
            _ = GlideMicBufferWrite(buffer, $0.baseAddress, $0.count)
        }
    }

    /// Permanently silence this hold without waiting for the voice queue or HAL.
    func mute() {
        lifetime.withLock {
            if let buffer { GlideMicBufferMute(buffer) }
        }
    }

    func stop() {
        let detached = lifetime.withLock { () -> OpaquePointer? in
            guard let buffer else { return nil }
            GlideMicBufferMute(buffer)
            self.buffer = nil
            return buffer
        }
        guard let detached else { return }
        _ = endpoint.setGate(open: false)
        endpoint.stop()
        GlideMicBufferDestroy(detached)
    }

    deinit { stop() }
}

protocol GlideAudioEndpoint: AnyObject {
    func start(_ buffer: OpaquePointer) -> Bool
    func setGate(open: Bool) -> Bool
    func stop()
}

/// Resolve the driver's exact UID, bind a device-specific HAL output unit,
/// and verify the binding before opening the gate. Never use default audio.
private final class GlideHALDevice: GlideAudioEndpoint {
    private static let uid = "local.glide.remote.GlideMicrophone" as CFString
    private static let gate: AudioObjectPropertySelector = 0x676d6963 // 'gmic'
    private let device: AudioDeviceID
    private var unit: AudioUnit?

    private init(device: AudioDeviceID) { self.device = device }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func find() -> GlideHALDevice? {
        var lookup = address(kAudioHardwarePropertyTranslateUIDToDevice)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafePointer(to: uid) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &lookup,
                UInt32(MemoryLayout<CFString>.size), $0, &size, &id)
        }
        var property = address(gate)
        guard status == noErr, id != kAudioObjectUnknown,
              AudioObjectHasProperty(id, &property) else { return nil }
        return GlideHALDevice(device: id)
    }

    func start(_ buffer: OpaquePointer) -> Bool {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description),
              AudioComponentInstanceNew(component, &unit) == noErr, let unit else { return false }

        func set<T>(_ id: AudioUnitPropertyID, _ scope: AudioUnitScope, _ bus: UInt32, _ value: T) -> Bool {
            withUnsafePointer(to: value) {
                AudioUnitSetProperty(unit, id, scope, bus, $0, UInt32(MemoryLayout<T>.size)) == noErr
            }
        }
        let format = AudioStreamBasicDescription(
            mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        let callback = AURenderCallbackStruct(inputProc: GlideMicRender,
                                              inputProcRefCon: UnsafeMutableRawPointer(buffer))
        return set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, UInt32(0))
            && set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, UInt32(1))
            && set(kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, device)
            && set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, format)
            && set(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, callback)
            && AudioUnitInitialize(unit) == noErr
            && boundToDriver(unit)
            && AudioOutputUnitStart(unit) == noErr
            && boundToDriver(unit)
    }

    private func boundToDriver(_ unit: AudioUnit) -> Bool {
        var actual = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        return AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                    kAudioUnitScope_Global, 0, &actual, &size) == noErr
            && actual == device
    }

    func setGate(open: Bool) -> Bool {
        var address = Self.address(Self.gate)
        let state = (open ? "open" : "closed") as CFString
        return withUnsafePointer(to: state) {
            AudioObjectSetPropertyData(device, &address, 0, nil,
                                       UInt32(MemoryLayout<CFString>.size), $0) == noErr
        }
    }

    func stop() {
        guard let unit else { return }
        AudioOutputUnitStop(unit)
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
        self.unit = nil
    }
}
