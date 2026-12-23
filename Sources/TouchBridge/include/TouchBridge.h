#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// MultitouchSupport's 64-bit contact layout. Only the state and normalized
// position are used. The remaining bytes preserve the stride for finger two.
typedef struct {
    uint8_t frameInfo[20];
    uint32_t state;
    uint8_t identifiers[8];
    float x, y;
    uint8_t otherMeasurements[56];
} TBContact;

typedef void (*TBCallback)(const void *device, const TBContact *contacts,
                           size_t count, double time, size_t frame, void *token);

bool TBAvailable(void);
bool TBConnected(const void *device);
const void *TBStart(int32_t product, TBCallback callback, uintptr_t token);
void TBStop(const void *device, TBCallback callback);
