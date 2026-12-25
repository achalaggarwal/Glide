#include "GlideDevice.h"
#include <stddef.h>
#include <string.h>

static const AudioStreamBasicDescription format = {
    .mSampleRate = SampleRate, .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
    .mBytesPerPacket = sizeof(Float32), .mFramesPerPacket = 1, .mBytesPerFrame = sizeof(Float32),
    .mChannelsPerFrame = 1, .mBitsPerChannel = 32
};

// All property callbacks share one definition of each property and its size.
// A NULL destination asks only for the size and never retains CF objects.
typedef struct {
    void *destination;
    UInt32 capacity;
    UInt32 size;
    const void *qualifier;
    UInt32 qualifierSize;
} Reply;

static OSStatus bytes(Reply *reply, const void *value, UInt32 length) {
    if (reply->destination && length > reply->capacity) return kAudioHardwareBadPropertySizeError;
    if (reply->destination && length) memcpy(reply->destination, value, length);
    reply->size = length;
    return noErr;
}

static OSStatus number(Reply *reply, UInt32 value) {
    return bytes(reply, &value, sizeof(value));
}

static OSStatus string(Reply *reply, CFStringRef value) {
    OSStatus status = bytes(reply, &value, sizeof(value));
    if (reply->destination && status == noErr) CFRetain(value);
    return status;
}

static OSStatus streams(Reply *reply, AudioObjectPropertyScope scope) {
    const AudioObjectID ids[] = { Input, Output };
    if (scope == kAudioObjectPropertyScopeInput) return number(reply, Input);
    if (scope == kAudioObjectPropertyScopeOutput) return number(reply, Output);
    if (scope != kAudioObjectPropertyScopeGlobal) return bytes(reply, NULL, 0);
    if (reply->destination && reply->capacity < sizeof(ids)) return number(reply, Input);
    return bytes(reply, ids, sizeof(ids));
}

static OSStatus pluginProperty(UInt32 selector, Reply *reply) {
    switch (selector) {
        case kAudioPlugInPropertyBundleID:
            return string(reply, CFSTR(GLIDE_DEVICE_UID ".driver"));
        case kAudioPlugInPropertyResourceBundle: return string(reply, CFSTR(""));
        case kAudioPlugInPropertyDeviceList: return number(reply, Device);
        case kAudioPlugInPropertyBoxList:
        case kAudioPlugInPropertyClockDeviceList: return bytes(reply, NULL, 0);
        case kAudioPlugInPropertyTranslateUIDToBox:
        case kAudioPlugInPropertyTranslateUIDToClockDevice: return number(reply, kAudioObjectUnknown);
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            if (!reply->destination) return number(reply, 0);
            CFStringRef uid;
            if (!reply->qualifier || reply->qualifierSize != sizeof(uid)) return kAudioHardwareBadPropertySizeError;
            memcpy(&uid, reply->qualifier, sizeof(uid));
            bool match = uid && CFEqual(uid, CFSTR(GLIDE_DEVICE_UID));
            return number(reply, match ? Device : kAudioObjectUnknown);
        }
        default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus deviceProperty(const Address *address, Reply *reply) {
    AudioObjectPropertyScope scope = address->mScope;
    switch (address->mSelector) {
        case kAudioDevicePropertyDeviceUID: return string(reply, CFSTR(GLIDE_DEVICE_UID));
        case kAudioDevicePropertyModelUID: return string(reply, CFSTR(GLIDE_DEVICE_UID ".v1"));
        case kAudioDevicePropertyTransportType: return number(reply, kAudioDeviceTransportTypeVirtual);
        case kAudioDevicePropertyRelatedDevices: return number(reply, Device);
        case kAudioDevicePropertyClockDomain:
        case kAudioDevicePropertyIsHidden:
        case kAudioDevicePropertyLatency:
        case kAudioDevicePropertySafetyOffset:
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        // The macOS 15 SDK lacks the names for these Core Audio selectors.
        case 'resc': // kAudioDevicePropertyWantsControlsRestored
        case 'resf': // kAudioDevicePropertyWantsStreamFormatsRestored
            return number(reply, 0);
        case kAudioDevicePropertyDeviceIsAlive:
        case kAudioDevicePropertyClockIsStable: return number(reply, 1);
        case kAudioDevicePropertyDeviceIsRunning: return number(reply, isRunning());
        case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            return number(reply, scope == kAudioObjectPropertyScopeInput);
        case kAudioDevicePropertyClockAlgorithm: return number(reply, kAudioDeviceClockAlgorithmRaw);
        case kAudioDevicePropertyZeroTimeStampPeriod: return number(reply, Period);
        case kAudioDevicePropertyStreams: return streams(reply, scope);
        case kAudioObjectPropertyControlList: return bytes(reply, NULL, 0);
        case kAudioDevicePropertyNominalSampleRate:
            return bytes(reply, &format.mSampleRate, sizeof(format.mSampleRate));
        case kAudioDevicePropertyAvailableNominalSampleRates: {
            AudioValueRange rate = { SampleRate, SampleRate };
            return bytes(reply, &rate, sizeof(rate));
        }
        case kAudioDevicePropertyPreferredChannelsForStereo: {
            UInt32 channels[] = { 1, 1 };
            return bytes(reply, channels, sizeof(channels));
        }
        case kAudioDevicePropertyPreferredChannelLayout: {
            AudioChannelLayout layout = { .mChannelLayoutTag = kAudioChannelLayoutTag_Mono };
            return bytes(reply, &layout, offsetof(AudioChannelLayout, mChannelDescriptions));
        }
        case kAudioObjectPropertyCustomPropertyInfoList: {
            AudioServerPlugInCustomPropertyInfo info = {
                Gate, kAudioServerPlugInCustomPropertyDataTypeCFString, kAudioServerPlugInCustomPropertyDataTypeNone
            };
            return bytes(reply, &info, sizeof(info));
        }
        case Gate: return string(reply, gateOpen() ? CFSTR("open") : CFSTR("closed"));
        default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus streamProperty(AudioObjectID object, UInt32 selector, Reply *reply) {
    switch (selector) {
        case kAudioStreamPropertyIsActive: return number(reply, streamActive(object));
        case kAudioStreamPropertyDirection: return number(reply, object == Input);
        case kAudioStreamPropertyTerminalType:
            return number(reply, object == Input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine);
        case kAudioStreamPropertyStartingChannel: return number(reply, 1);
        case kAudioStreamPropertyLatency: return number(reply, 0);
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat: return bytes(reply, &format, sizeof(format));
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: {
            AudioStreamRangedDescription range = { format, { SampleRate, SampleRate } };
            return bytes(reply, &range, sizeof(range));
        }
        default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus property(AudioObjectID object, const Address *address, Reply *reply) {
    if (object < Plugin || object > Output) return kAudioHardwareBadObjectError;
    if (!address || address->mElement != kAudioObjectPropertyElementMain)
        return kAudioHardwareUnknownPropertyError;
    switch (address->mSelector) {
        case kAudioObjectPropertyBaseClass: return number(reply, kAudioObjectClassID);
        case kAudioObjectPropertyClass:
            return number(reply, object == Plugin ? kAudioPlugInClassID :
                                 object == Device ? kAudioDeviceClassID : kAudioStreamClassID);
        case kAudioObjectPropertyOwner:
            return number(reply, object == Plugin ? kAudioObjectUnknown : object == Device ? Plugin : Device);
        case kAudioObjectPropertyName:
        case kAudioObjectPropertyModelName:
            return string(reply, object == Output ? CFSTR("Glide Send") : CFSTR("Glide Microphone"));
        case kAudioObjectPropertyManufacturer: return string(reply, CFSTR("Glide"));
        case kAudioObjectPropertyOwnedObjects:
            if (object == Plugin) return number(reply, Device);
            if (object == Device) return streams(reply, address->mScope);
            return bytes(reply, NULL, 0);
    }
    if (object == Plugin) return pluginProperty(address->mSelector, reply);
    if (object == Device) return deviceProperty(address, reply);
    return streamProperty(object, address->mSelector, reply);
}

Boolean hasProperty(Driver driver, AudioObjectID object, pid_t pid, const Address *address) {
    return property(object, address, &(Reply){0}) == noErr;
}

OSStatus dataSize(Driver driver, AudioObjectID object, pid_t pid, const Address *address,
                  UInt32 qualifierSize, const void *qualifier, UInt32 *size) {
    if (!size) return kAudioHardwareIllegalOperationError;
    Reply reply = {0};
    OSStatus status = property(object, address, &reply);
    *size = reply.size;
    return status;
}

OSStatus getData(Driver driver, AudioObjectID object, pid_t pid, const Address *address,
                 UInt32 qualifierSize, const void *qualifier, UInt32 capacity, UInt32 *size, void *out) {
    if (!size || (!out && capacity)) return kAudioHardwareIllegalOperationError;
    Reply reply = { out, capacity, 0, qualifier, qualifierSize };
    OSStatus status = property(object, address, &reply);
    *size = reply.size;
    if (!out && reply.size) return kAudioHardwareBadPropertySizeError;
    return status;
}

OSStatus isSettable(Driver driver, AudioObjectID object, pid_t pid, const Address *address, Boolean *result) {
    if (!result) return kAudioHardwareIllegalOperationError;
    OSStatus status = property(object, address, &(Reply){0});
    if (status != noErr) return status;
    UInt32 selector = address->mSelector;
    *result = selector == kAudioDevicePropertyNominalSampleRate || selector == Gate ||
              selector == kAudioStreamPropertyIsActive || selector == kAudioStreamPropertyVirtualFormat ||
              selector == kAudioStreamPropertyPhysicalFormat;
    return noErr;
}

OSStatus setData(Driver driver, AudioObjectID object, pid_t pid, const Address *address,
                 UInt32 qualifierSize, const void *qualifier, UInt32 size, const void *data) {
    if (!data) return kAudioHardwareIllegalOperationError;
    Boolean settable;
    OSStatus status = isSettable(driver, object, pid, address, &settable);
    if (status != noErr) return status;
    if (!settable) return kAudioHardwareUnsupportedOperationError;
    switch (address->mSelector) {
        case Gate: {
            CFStringRef value;
            if (size != sizeof(value)) return kAudioHardwareBadPropertySizeError;
            memcpy(&value, data, sizeof(value));
            if (!value) return kAudioHardwareIllegalOperationError;
            if (CFEqual(value, CFSTR("closed"))) return setGate(false, pid);
            if (CFEqual(value, CFSTR("open"))) return setGate(true, pid);
            return kAudioHardwareIllegalOperationError;
        }
        case kAudioStreamPropertyIsActive: {
            UInt32 enabled;
            if (size != sizeof(enabled)) return kAudioHardwareBadPropertySizeError;
            memcpy(&enabled, data, sizeof(enabled));
            setStreamActive(object, enabled != 0);
            return noErr;
        }
        case kAudioDevicePropertyNominalSampleRate: {
            Float64 rate;
            if (size != sizeof(rate)) return kAudioHardwareBadPropertySizeError;
            memcpy(&rate, data, sizeof(rate));
            return rate == SampleRate ? noErr : kAudioDeviceUnsupportedFormatError;
        }
        default: {
            AudioStreamBasicDescription request;
            if (size != sizeof(request)) return kAudioHardwareBadPropertySizeError;
            memcpy(&request, data, sizeof(request));
            request.mReserved = 0;
            return memcmp(&request, &format, sizeof(format)) ? kAudioDeviceUnsupportedFormatError : noErr;
        }
    }
}
