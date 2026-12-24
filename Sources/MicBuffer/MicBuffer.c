#include "MicBuffer.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// One writer, one render thread. The producer publishes only whole packets.
enum { capacity = 8192, mask = capacity - 1 };
struct GlideMicBuffer {
    _Atomic uint32_t head, tail;
    _Atomic bool muted;
    float previous;
    bool started;
    float pcm[capacity];
};

GlideMicBuffer *GlideMicBufferCreate(void) {
    return calloc(1, sizeof(GlideMicBuffer));
}

void GlideMicBufferMute(GlideMicBuffer *buffer) {
    atomic_store_explicit(&buffer->muted, true, memory_order_release);
}

void GlideMicBufferDestroy(GlideMicBuffer *buffer) {
    free(buffer);
}

bool GlideMicBufferWrite(GlideMicBuffer *buffer, const int16_t *samples, size_t count) {
    if (!buffer || !samples || !count || count > capacity / 3) return false;
    if (atomic_load_explicit(&buffer->muted, memory_order_acquire)) return false;
    uint32_t head = atomic_load_explicit(&buffer->head, memory_order_relaxed);
    uint32_t tail = atomic_load_explicit(&buffer->tail, memory_order_acquire);
    if (head - tail + 3 * count > capacity) return false;

    // Interpolate from the previous frame's last sample across packet seams.
    float previous = buffer->started ? buffer->previous : samples[0] / 32768.0f;
    for (size_t i = 0; i < count; ++i) {
        float sample = samples[i] / 32768.0f;
        float step = (sample - previous) / 3;
        buffer->pcm[head++ & mask] = previous + step;
        buffer->pcm[head++ & mask] = sample - step;
        buffer->pcm[head++ & mask] = sample;
        previous = sample;
    }
    if (atomic_load_explicit(&buffer->muted, memory_order_acquire)) return false;
    buffer->previous = previous;
    buffer->started = true;
    atomic_store_explicit(&buffer->head, head, memory_order_release);
    return true;
}

OSStatus GlideMicRender(void *context, AudioUnitRenderActionFlags *flags,
                        const AudioTimeStamp *time, UInt32 bus, UInt32 frames,
                        AudioBufferList *output) {
    (void)time;
    GlideMicBuffer *buffer = context;
    if (!buffer || bus || !output || output->mNumberBuffers != 1) return kAudio_ParamError;
    AudioBuffer *mono = &output->mBuffers[0];
    if (mono->mNumberChannels != 1 || !mono->mData || frames > mono->mDataByteSize / sizeof(float))
        return kAudio_ParamError;

    float *pcm = mono->mData;
    if (atomic_load_explicit(&buffer->muted, memory_order_acquire)) {
        memset(pcm, 0, frames * sizeof(float));
        *flags |= kAudioUnitRenderAction_OutputIsSilence;
        return noErr;
    }
    uint32_t tail = atomic_load_explicit(&buffer->tail, memory_order_relaxed);
    uint32_t available = atomic_load_explicit(&buffer->head, memory_order_acquire) - tail;
    uint32_t count = available < frames ? available : frames;
    for (uint32_t i = 0; i < count; ++i)
        pcm[i] = buffer->pcm[tail++ & mask];
    atomic_store_explicit(&buffer->tail, tail, memory_order_release);
    memset(pcm + count, 0, (frames - count) * sizeof(float));
    // Release can race the copy. Discard the entire slice if it did.
    if (atomic_load_explicit(&buffer->muted, memory_order_acquire)) {
        memset(pcm, 0, frames * sizeof(float));
        count = 0;
    }
    if (!count) *flags |= kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
}
