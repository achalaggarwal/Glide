#pragma once

#include <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>
#include <stdint.h>

typedef struct GlideMicBuffer GlideMicBuffer;

GlideMicBuffer * _Nullable GlideMicBufferCreate(void);
void GlideMicBufferMute(GlideMicBuffer * _Nonnull buffer);
void GlideMicBufferDestroy(GlideMicBuffer * _Nonnull buffer);

// Producer accepts complete 16 kHz mono frames. The Audio Unit consumes
// 48 kHz mono Float32 in its own hardware-sized slices.
bool GlideMicBufferWrite(GlideMicBuffer * _Nonnull buffer, const int16_t * _Nullable samples, size_t count);
OSStatus GlideMicRender(void * _Nonnull context, AudioUnitRenderActionFlags * _Nonnull flags,
                        const AudioTimeStamp * _Nonnull time, UInt32 bus, UInt32 frames,
                        AudioBufferList * _Nullable output);
