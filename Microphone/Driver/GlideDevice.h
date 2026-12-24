#pragma once

#include <CoreAudio/AudioServerPlugIn.h>
#include <stdbool.h>

// The integrated build supplies the identifier of its signed Glide.app.
#define GLIDE_DEVICE_UID "local.glide.remote.GlideMicrophone"
#ifndef GLIDE_CLIENT_ID
#error "The integrated driver requires a signed app identifier"
#endif

enum {
    Plugin = kAudioObjectPlugInObject,
    Device = 2, Input = 3, Output = 4,
    SampleRate = 48000, Gate = 'gmic',
    // HAL requires at least 10923 frames between zero timestamps.
    Period = 16384
};

typedef AudioServerPlugInDriverRef Driver;
typedef AudioServerPlugInIOCycleInfo Cycle;
typedef AudioObjectPropertyAddress Address;
typedef AudioServerPlugInClientInfo Client;

bool isRunning(void);
bool gateOpen(void);
OSStatus setGate(bool open, pid_t process);
bool streamActive(AudioObjectID stream);
void setStreamActive(AudioObjectID stream, bool active);

Boolean hasProperty(Driver, AudioObjectID, pid_t, const Address *);
OSStatus isSettable(Driver, AudioObjectID, pid_t, const Address *, Boolean *);
OSStatus dataSize(Driver, AudioObjectID, pid_t, const Address *, UInt32, const void *, UInt32 *);
OSStatus getData(Driver, AudioObjectID, pid_t, const Address *, UInt32, const void *, UInt32, UInt32 *, void *);
OSStatus setData(Driver, AudioObjectID, pid_t, const Address *, UInt32, const void *, UInt32, const void *);
