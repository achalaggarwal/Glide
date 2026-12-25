#include "GlideDevice.h"
#include <CoreAudio/HostTime.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

// Older AudioServerPlugIn headers declare these same callbacks without
// the nonblocking annotation. Keep the SDK's checks wherever available.
#ifndef CA_REALTIME_API
#define CA_REALTIME_API
#endif

static AudioServerPlugInHostRef host;
static AudioServerPlugInDriverInterface interface;
static AudioServerPlugInDriverInterface *instance = &interface;
static _Atomic UInt32 references;

static ULONG retain(void *object) {
    return atomic_fetch_add(&references, 1) + 1;
}

static ULONG release(void *object) {
    UInt32 count = atomic_load(&references);
    while (count && !atomic_compare_exchange_weak(&references, &count, count - 1)) {}
    return count ? count - 1 : 0;
}

static HRESULT queryInterface(void *object, REFIID requested, LPVOID *out) {
    if (!out) return E_POINTER;
    *out = NULL;
    CFUUIDRef uuid = CFUUIDCreateFromUUIDBytes(NULL, requested);
    bool matches = CFEqual(uuid, IUnknownUUID) || CFEqual(uuid, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(uuid);
    if (!matches || object != &instance) return E_NOINTERFACE;
    retain(object);
    *out = object;
    return S_OK;
}

__attribute__((visibility("default")))
void *GlideMicrophoneFactory(CFAllocatorRef allocator, CFUUIDRef requested) {
    if (!requested || !CFEqual(requested, kAudioServerPlugInTypeUUID)) return NULL;
    retain(&instance);
    return &instance;
}

// Only lifecycle callbacks take this mutex. IO always works from atomic snapshots.
static pthread_mutex_t lifecycle = PTHREAD_MUTEX_INITIALIZER;
static _Atomic UInt32 starts;
static _Atomic UInt64 anchor;
static double ticksPerFrame;
static _Atomic bool active[2] = { true, true };
static _Atomic UInt32 generation = 1;
static _Atomic bool transmitting;

// The host's bundle ID is a routing filter. It does not verify code signatures.
// Support overlapping AUHAL instances during an app restart. A stopped client
// keeps its slot until RemoveDeviceClient or another StartIO.
enum { MaxSenders = 16 };
static const UInt64 stopped = 1ULL << 32;
static _Atomic UInt64 senders[MaxSenders];
static pid_t senderPIDs[MaxSenders];

bool gateOpen(void) { return transmitting; }

static bool registered(pid_t pid) {
    for (int i = 0; i < MaxSenders; ++i) {
        if (senders[i] && !(senders[i] & stopped) && (!pid || senderPIDs[i] == pid)) return true;
    }
    return false;
}

// Core Audio can keep the device running for a listener between push-to-talk
// sessions. Explicitly end each transmission before stopping the app's unit.
OSStatus setGate(bool open, pid_t pid) {
    pthread_mutex_lock(&lifecycle);
    if (open && (!starts || !registered(pid))) {
        pthread_mutex_unlock(&lifecycle);
        return kAudioDevicePermissionsError;
    }
    transmitting = false;
    ++generation;
    transmitting = open;
    pthread_mutex_unlock(&lifecycle);
    return noErr;
}

static OSStatus initialize(Driver driver, AudioServerPlugInHostRef server) {
    host = server;
    // CoreAudio's host-time functions are real-time safe and independent of
    // the client HAL API, which must never be called from a server plug-in.
    ticksPerFrame = AudioGetHostClockFrequency() / SampleRate;
    if (!(ticksPerFrame > 0)) return kAudioHardwareUnspecifiedError;
    anchor = AudioGetCurrentHostTime();
    return noErr;
}

static OSStatus createDevice(Driver driver, CFDictionaryRef description, const Client *client, AudioObjectID *out) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus destroyDevice(Driver driver, AudioObjectID device) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus configuration(Driver driver, AudioObjectID device, UInt64 action, void *info) {
    // The plug-in never requests a configuration change. Both streams are fixed.
    return device == Device ? noErr : kAudioHardwareBadDeviceError;
}

static int findSender(UInt32 id) {
    for (int i = 0; i < MaxSenders; ++i) {
        if ((UInt32)senders[i] == id) return i;
    }
    return -1;
}

static OSStatus removeClient(Driver driver, AudioObjectID device, const Client *client) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    if (!client || !client->mClientID) return noErr;
    pthread_mutex_lock(&lifecycle);
    int slot = findSender(client->mClientID);
    if (slot >= 0) {
        senders[slot] = 0;
        if (!registered(0)) transmitting = false;
        ++generation;
    }
    pthread_mutex_unlock(&lifecycle);
    return noErr;
}

static OSStatus addClient(Driver driver, AudioObjectID device, const Client *client) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    if (!client || !client->mClientID) return noErr;
    if (!client->mBundleID || !CFEqual(client->mBundleID, CFSTR(GLIDE_CLIENT_ID))) {
        // Even a reused client ID must be rejected if its identity changes.
        return removeClient(driver, device, client);
    }
    pthread_mutex_lock(&lifecycle);
    int slot = findSender(client->mClientID);
    if (slot < 0) slot = findSender(0);
    if (slot >= 0) {
        senderPIDs[slot] = client->mProcessID;
        senders[slot] = client->mClientID;
    }
    pthread_mutex_unlock(&lifecycle);
    return slot < 0 ? kAudioHardwareNotReadyError : noErr;
}

bool isRunning(void) { return starts != 0; }
bool streamActive(AudioObjectID stream) { return active[stream - Input]; }

void setStreamActive(AudioObjectID stream, bool enabled) {
    if (atomic_exchange(&active[stream - Input], enabled) != enabled) {
        ++generation;
        Address address = { kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal, 0 };
        if (host && host->PropertiesChanged) host->PropertiesChanged(host, stream, 1, &address);
    }
}

static OSStatus startIO(Driver driver, AudioObjectID device, UInt32 client) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&lifecycle);
    if (!starts) {
        anchor = AudioGetCurrentHostTime();
        ++generation;
    }
    // Some hosts start the whole device once for multiple clients. Registration
    // is enough to accept a client's ProcessOutput while the device is running.
    for (int i = 0; i < MaxSenders; ++i) {
        if (!starts || (UInt32)senders[i] == client) senders[i] &= ~stopped;
    }
    ++starts;
    pthread_mutex_unlock(&lifecycle);
    return noErr;
}

static OSStatus stopIO(Driver driver, AudioObjectID device, UInt32 client) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    pthread_mutex_lock(&lifecycle);
    if (starts) --starts;
    int slot = client ? findSender(client) : -1;
    if (slot >= 0) senders[slot] |= stopped;
    if (!starts || !registered(0)) transmitting = false;
    if (slot >= 0 || !starts) ++generation;
    pthread_mutex_unlock(&lifecycle);
    return noErr;
}

static OSStatus zeroTime(Driver driver, AudioObjectID device, UInt32 client, Float64 *sampleTime,
                         UInt64 *hostTime, UInt64 *seed) CA_REALTIME_API {
    if (device != Device) return kAudioHardwareBadDeviceError;
    UInt64 origin = anchor;
    UInt64 elapsed = AudioGetCurrentHostTime() - origin;
    UInt64 periods = (UInt64)(elapsed / (Period * ticksPerFrame));
    *sampleTime = (Float64)periods * Period;
    *hostTime = origin + (UInt64)(*sampleTime * ticksPerFrame);
    *seed = origin;
    return noErr;
}

static OSStatus willDo(Driver driver, AudioObjectID device, UInt32 client, UInt32 operation,
                       Boolean *accepted, Boolean *inPlace) {
    if (device != Device) return kAudioHardwareBadDeviceError;
    *inPlace = true;
    *accepted = operation == kAudioServerPlugInIOOperationReadInput ||
                operation == kAudioServerPlugInIOOperationProcessOutput ||
                operation == kAudioServerPlugInIOOperationWriteMix;
    return noErr;
}

static OSStatus boundary(Driver driver, AudioObjectID device, UInt32 client, UInt32 operation,
                         UInt32 count, const Cycle *cycle) CA_REALTIME_API {
    return device == Device ? noErr : kAudioHardwareBadDeviceError;
}

// The ring indexes *absolute device sample time*, never FIFO position. A missing
// frame is silence. A slot's index supplies the low 14 bits of its frame number.
// The tag holds 32 more bits (~46 years at 48 kHz) and the routing generation.
// Invalidating a generation drops every outstanding frame in constant time.
typedef struct {
    _Atomic UInt64 tag;
    _Atomic Float32 value;
} Frame;
static Frame ring[Period];
static atomic_flag writing = ATOMIC_FLAG_INIT;
_Static_assert(__atomic_always_lock_free(sizeof(UInt64), 0), "Requires lock-free timestamps");
_Static_assert(__atomic_always_lock_free(sizeof(Float32), 0), "Requires lock-free samples");

static UInt64 tagFor(UInt32 epoch, UInt64 frame) {
    return ((UInt64)epoch << 32) | (frame / Period);
}

static bool canSend(UInt32 client) {
    if (!client) return false;
    for (int i = 0; i < MaxSenders; ++i) {
        if (senders[i] == client) return true;
    }
    return false;
}

static OSStatus process(Driver driver, AudioObjectID device, AudioObjectID stream, UInt32 client,
                        UInt32 operation, UInt32 count, const Cycle *cycle,
                        void *buffer, void *secondary) CA_REALTIME_API {
    if (device != Device) return kAudioHardwareBadDeviceError;
    if (operation == kAudioServerPlugInIOOperationWriteMix) return noErr; // Never route the system mix.
    bool reading = operation == kAudioServerPlugInIOOperationReadInput;
    if (!reading && operation != kAudioServerPlugInIOOperationProcessOutput)
        return kAudioHardwareUnsupportedOperationError;
    if (stream != (reading ? Input : Output)) return kAudioHardwareBadStreamError;
    if (!buffer || !cycle || count > Period) return kAudioHardwareIllegalOperationError;

    Float32 *samples = buffer;
    Float64 time = reading ? cycle->mInputTime.mSampleTime : cycle->mOutputTime.mSampleTime;
    UInt32 epoch = generation;
    if (!starts || !transmitting || !active[0] || !active[1] || !(time >= 0 && time < 0x1p46 - Period)) {
        if (reading) memset(samples, 0, count * sizeof(Float32));
        return noErr;
    }

    UInt64 first = (UInt64)(time + 0.5);
    if (reading) {
        for (UInt32 i = 0; i < count; ++i) {
            Frame *slot = &ring[(first + i) % Period];
            UInt64 expected = tagFor(epoch, first + i);
            Float32 value = slot->tag == expected ? slot->value : 0;
            samples[i] = slot->tag == expected ? value : 0;
        }
        if (generation != epoch) memset(samples, 0, count * sizeof(Float32));
    } else if (canSend(client) && !atomic_flag_test_and_set(&writing)) {
        // Never block the real-time thread if two authorized clients overlap.
        for (UInt32 i = 0; i < count; ++i) {
            Frame *slot = &ring[(first + i) % Period];
            slot->tag = 0;
            slot->value = isfinite(samples[i]) ? samples[i] : 0;
            slot->tag = tagFor(epoch, first + i);
        }
        atomic_flag_clear(&writing);
    }
    return noErr;
}

static AudioServerPlugInDriverInterface interface = {
    .QueryInterface = queryInterface, .AddRef = retain, .Release = release,
    .Initialize = initialize, .CreateDevice = createDevice, .DestroyDevice = destroyDevice,
    .AddDeviceClient = addClient, .RemoveDeviceClient = removeClient,
    .PerformDeviceConfigurationChange = configuration, .AbortDeviceConfigurationChange = configuration,
    .HasProperty = hasProperty, .IsPropertySettable = isSettable,
    .GetPropertyDataSize = dataSize, .GetPropertyData = getData, .SetPropertyData = setData,
    .StartIO = startIO, .StopIO = stopIO, .GetZeroTimeStamp = zeroTime,
    .WillDoIOOperation = willDo, .BeginIOOperation = boundary,
    .DoIOOperation = process, .EndIOOperation = boundary,
};
