// In-process HAL fixture. Loads the built CFPlugIn without registering it with
// the system, using any devices or calling the client Core Audio framework.
#include "GlideDevice.h"
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static Driver driver;
static const AudioObjectPropertyScope global = kAudioObjectPropertyScopeGlobal;
static const AudioObjectPropertyScope input = kAudioObjectPropertyScopeInput;
static const AudioObjectPropertyScope output = kAudioObjectPropertyScopeOutput;

static void get(AudioObjectID object, UInt32 selector, UInt32 scope, void *buffer, UInt32 size) {
    Address address = { selector, scope, 0 };
    UInt32 actual;
    assert((*driver)->HasProperty(driver, object, 0, &address));
    assert(!(*driver)->GetPropertyDataSize(driver, object, 0, &address, 0, NULL, &actual));
    assert(actual == size);
    assert(!(*driver)->GetPropertyData(driver, object, 0, &address, 0, NULL, size, &actual, buffer));
    assert(actual == size);
}

static UInt32 integer(AudioObjectID object, UInt32 selector, UInt32 scope) {
    UInt32 value;
    get(object, selector, scope, &value, sizeof(value));
    return value;
}

static void properties(CFBundleRef bundle) {
    CFStringRef uid, name, identifier;
    get(Plugin, kAudioPlugInPropertyBundleID, global, &identifier, sizeof(identifier));
    assert(CFEqual(identifier, CFBundleGetIdentifier(bundle)));
    CFRelease(identifier);
    get(Device, kAudioDevicePropertyDeviceUID, global, &uid, sizeof(uid));
    get(Device, kAudioObjectPropertyName, global, &name, sizeof(name));
    assert(CFEqual(uid, CFSTR("local.glide.remote.GlideMicrophone")));
    assert(CFEqual(name, CFSTR("Glide Microphone")));
    Address translate = { kAudioPlugInPropertyTranslateUIDToDevice, global, 0 };
    UInt32 id = 0, actual;
    assert(!(*driver)->GetPropertyData(driver, Plugin, 0, &translate, sizeof(uid), &uid, sizeof(id), &actual, &id));
    assert(id == Device);
    assert(!(*driver)->GetPropertyData(driver, Plugin, 0, &translate, sizeof(name), &name, sizeof(id), &actual, &id));
    assert(id == kAudioObjectUnknown);
    CFRelease(uid);
    CFRelease(name);

    assert(integer(Plugin, kAudioPlugInPropertyDeviceList, global) == Device);
    assert(integer(Device, kAudioDevicePropertyStreams, input) == Input);
    assert(integer(Device, kAudioDevicePropertyStreams, output) == Output);
    assert(integer(Device, kAudioDevicePropertyDeviceCanBeDefaultDevice, input));
    assert(!integer(Device, kAudioDevicePropertyDeviceCanBeDefaultDevice, output));
    assert(!integer(Device, kAudioDevicePropertyDeviceCanBeDefaultSystemDevice, output));
    assert(!integer(Device, 'resc', global));
    assert(!integer(Device, 'resf', global));
    assert(integer(Input, kAudioStreamPropertyTerminalType, global) == kAudioStreamTerminalTypeMicrophone);
    assert(integer(Input, kAudioStreamPropertyDirection, global));
    assert(!integer(Output, kAudioStreamPropertyDirection, global));
    AudioServerPlugInCustomPropertyInfo custom;
    get(Device, kAudioObjectPropertyCustomPropertyInfoList, global, &custom, sizeof(custom));
    assert(custom.mSelector == 0x676d6963 && custom.mPropertyDataType == kAudioServerPlugInCustomPropertyDataTypeCFString);

    for (UInt32 stream = Input; stream <= Output; ++stream) {
        AudioStreamBasicDescription f;
        get(stream, kAudioStreamPropertyPhysicalFormat, global, &f, sizeof(f));
        assert(f.mSampleRate == 48000 && f.mChannelsPerFrame == 1 && f.mBytesPerFrame == 4);
        assert(f.mFormatID == kAudioFormatLinearPCM && f.mFormatFlags == kAudioFormatFlagsNativeFloatPacked);
        Address format = { kAudioStreamPropertyVirtualFormat, global, 0 };
        assert(!(*driver)->SetPropertyData(driver, stream, 0, &format, 0, NULL, sizeof(f), &f));
        f.mSampleRate = 16000;
        assert((*driver)->SetPropertyData(driver, stream, 0, &format, 0, NULL, sizeof(f), &f) ==
               kAudioDeviceUnsupportedFormatError);
        assert((*driver)->GetPropertyData(driver, stream, 0, &format, 0, NULL, 1, &actual, &f) ==
               kAudioHardwareBadPropertySizeError);
    }
}

static OSStatus gate(pid_t pid, CFStringRef mode) {
    Address address = { Gate, global, 0 };
    return (*driver)->SetPropertyData(driver, Device, pid, &address, 0, NULL, sizeof(mode), &mode);
}

static void runIO(UInt32 operation, UInt32 client, Float64 start, Float32 *samples, UInt32 frames) {
    UInt32 stream = operation == kAudioServerPlugInIOOperationReadInput ? Input : Output;
    Cycle cycle = {
        .mInputTime.mSampleTime = stream == Input ? start : start - frames,
        .mOutputTime.mSampleTime = stream == Input ? start + frames : start
    };
    Boolean accepted, inPlace;
    assert(!(*driver)->WillDoIOOperation(driver, Device, client, operation, &accepted, &inPlace));
    assert(accepted && inPlace);
    assert(!(*driver)->BeginIOOperation(driver, Device, client, operation, frames, &cycle));
    assert(!(*driver)->DoIOOperation(driver, Device, stream, client, operation, frames, &cycle, samples, NULL));
    assert(!(*driver)->EndIOOperation(driver, Device, client, operation, frames, &cycle));
}

static void expect(Float64 start, const Float32 *expected, UInt32 count) {
    Float32 actual[512];
    assert(count <= 512);
    memset(actual, 0xff, sizeof(actual));
    runIO(kAudioServerPlugInIOOperationReadInput, 0, start, actual, count);
    for (UInt32 i = 0; i < count; ++i) assert(actual[i] == (expected ? expected[i] : 0));
}

static void continuousAudio(UInt32 sender) {
    // Output runs two blocks ahead of input. Cross several wraps with a
    // distinctive pattern, then drop one output block and resume.
    enum { block = 128 };
    Float32 wave[3][block];
    for (int n = 0; n < 512; ++n) {
        UInt32 t = 8 * Period + n * block;
        if (n >= 2) expect(t - 2 * block, n == 258 ? NULL : wave[(n - 2) % 3], block);
        for (int i = 0; i < block; ++i) wave[n % 3][i] = (Float32)(n * block + i) / 65536;
        if (n != 256)
            runIO(kAudioServerPlugInIOOperationProcessOutput, sender, t, wave[n % 3], block);
    }
}

static void audio(void) {
    Client listener = { 10, 100, true, CFSTR("other.app") };
    Client sender = { 20, 200, true, CFSTR(GLIDE_CLIENT_ID) };
    Client unnamed = { 30, 300, true, NULL };
    UInt32 send = kAudioServerPlugInIOOperationProcessOutput;
    UInt32 mix = kAudioServerPlugInIOOperationWriteMix;
    Float32 voice[] = { 0.125, 0.25, -0.25, -0.125 };
    Float32 unwanted[] = { 1, 1, 1, 1 };

    expect(0, NULL, 512);
    assert(!(*driver)->AddDeviceClient(driver, Device, &listener));
    assert(!(*driver)->AddDeviceClient(driver, Device, &unnamed));
    assert(!(*driver)->StartIO(driver, Device, listener.mClientID));
    assert(integer(Device, kAudioDevicePropertyDeviceIsRunning, global));
    assert(gate(listener.mProcessID, CFSTR("open")) == kAudioDevicePermissionsError);
    Client other = { 40, 400, true, CFSTR("org.example.anotherapp") };
    assert(!(*driver)->AddDeviceClient(driver, Device, &other));
    assert(gate(other.mProcessID, CFSTR("open")) == kAudioDevicePermissionsError);
    assert(!(*driver)->RemoveDeviceClient(driver, Device, &other));
    assert(!(*driver)->AddDeviceClient(driver, Device, &sender));

    Float64 sampleTime;
    UInt64 hostTime, seed;
    assert(!(*driver)->GetZeroTimeStamp(driver, Device, 10, &sampleTime, &hostTime, &seed));
    assert(sampleTime >= 0 && fmod(sampleTime, Period) == 0 && hostTime >= seed && seed != 0);

    // A listener can keep the device active across multiple transmissions.
    runIO(send, 20, 0, voice, 4);
    expect(0, NULL, 4);
    assert(gate(listener.mProcessID, CFSTR("open")) == kAudioDevicePermissionsError);
    assert(!gate(sender.mProcessID, CFSTR("open")));
    expect(0, NULL, 4);
    runIO(send, 10, 0, unwanted, 4);
    runIO(send, 30, 0, unwanted, 4);
    runIO(mix, 0, 0, unwanted, 4);
    expect(0, NULL, 4);
    runIO(send, 20, 0, voice, 4);
    runIO(send, 10, 0, unwanted, 4);
    runIO(mix, 0, 0, unwanted, 4);
    expect(0, voice, 4);
    expect(Period, NULL, 4);

    // Different callback lengths and crossing a ring boundary must not cause
    // stale or shifted audio. Any hole before/after this block reads as silence.
    runIO(send, 20, Period - 2, voice, 4);
    expect(Period - 4, (Float32[]){0, 0, 0.125, 0.25, -0.25, -0.125, 0, 0}, 8);
    expect(Period * 2 - 2, NULL, 4);
    runIO(send, 20, Period + 10, (Float32[]){NAN, INFINITY, 0.5}, 3);
    expect(Period + 10, (Float32[]){0, 0, 0.5}, 3);
    continuousAudio(sender.mClientID);

    // Closing is immediate, even for frames already queued in the future.
    UInt32 t = 13 * Period;
    runIO(send, 20, t, voice, 4);
    assert(!gate(sender.mProcessID, CFSTR("closed")));
    runIO(send, 20, t, voice, 4);
    expect(t, NULL, 4);
    assert(!gate(sender.mProcessID, CFSTR("open")));
    expect(t, NULL, 4);
    assert(!(*driver)->StartIO(driver, Device, 20));
    runIO(send, 20, t, voice, 4);
    expect(t, voice, 4);
    assert(!(*driver)->StopIO(driver, Device, 20));
    runIO(send, 20, t, voice, 4);
    expect(t, NULL, 4);
    assert(integer(Device, kAudioDevicePropertyDeviceIsRunning, global));

    assert(!(*driver)->StartIO(driver, Device, 20));
    assert(!gate(sender.mProcessID, CFSTR("open")));
    runIO(send, 20, t, voice, 4);
    expect(t, voice, 4);
    assert(!(*driver)->RemoveDeviceClient(driver, Device, &sender));
    runIO(send, 20, t, voice, 4);
    expect(t, NULL, 4);
    assert(!(*driver)->StopIO(driver, Device, 20));
    assert(!(*driver)->StopIO(driver, Device, 10));
    assert(!integer(Device, kAudioDevicePropertyDeviceIsRunning, global));
    assert(!(*driver)->RemoveDeviceClient(driver, Device, &listener));
    assert(!(*driver)->RemoveDeviceClient(driver, Device, &unnamed));
}

int main(int argc, char **argv) {
    assert(argc == 2);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)argv[1], strlen(argv[1]), true);
    CFPlugInRef plugin = CFPlugInCreate(NULL, url);
    assert(plugin);
    CFArrayRef factories = CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, plugin);
    assert(factories && CFArrayGetCount(factories) == 1);
    CFUUIDRef factory = CFArrayGetValueAtIndex(factories, 0);
    Driver unknown = CFPlugInInstanceCreate(NULL, factory, kAudioServerPlugInTypeUUID);
    assert(unknown);
    void *result;
    assert(!(*unknown)->QueryInterface(unknown, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &result));
    (*unknown)->Release(unknown);
    driver = result;
    AudioServerPlugInHostInterface mockHost = {0};
    assert(!(*driver)->Initialize(driver, &mockHost));
    properties(CFPlugInGetBundle(plugin));
    audio();
    (*driver)->Release(driver);
    CFRelease(factories);
    CFRelease(plugin);
    CFRelease(url);
    puts("Glide Microphone passed factory, device, clock, gate and PCM loopback tests.");
    return 0;
}
