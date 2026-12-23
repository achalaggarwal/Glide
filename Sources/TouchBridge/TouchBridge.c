#include "TouchBridge.h"
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/hid/IOHIDDeviceKeys.h>
#include <dlfcn.h>
#include <pthread.h>

_Static_assert(sizeof(TBContact) == 96 && offsetof(TBContact, x) == 32,
               "Unexpected touch contact layout");

static struct {
    CFArrayRef (*list)(void);
    bool (*builtIn)(CFTypeRef);
    io_service_t (*service)(CFTypeRef);
    int32_t (*family)(CFTypeRef, int32_t *);
    void (*subscribe)(CFTypeRef, TBCallback, void *);
    void (*unsubscribe)(CFTypeRef, TBCallback);
    int32_t (*start)(CFTypeRef, int);
    int32_t (*stop)(CFTypeRef);
} mt;

// Keep the framework loaded for the lifetime of the callback code. Missing
// symbols disable touch without affecting the independent button listener.
static void loadFramework(void) {
    void *handle = dlopen("/System/Library/PrivateFrameworks/"
                          "MultitouchSupport.framework/MultitouchSupport", RTLD_LOCAL | RTLD_NOW);
    if (!handle) return;
    mt.list = dlsym(handle, "MTDeviceCreateList");
    mt.builtIn = dlsym(handle, "MTDeviceIsBuiltIn");
    mt.service = dlsym(handle, "MTDeviceGetService");
    mt.family = dlsym(handle, "MTDeviceGetFamilyID");
    mt.subscribe = dlsym(handle, "MTRegisterContactFrameCallbackWithRefcon");
    mt.unsubscribe = dlsym(handle, "MTUnregisterContactFrameCallback");
    mt.start = dlsym(handle, "MTDeviceStart");
    mt.stop = dlsym(handle, "MTDeviceStop");
}

bool TBAvailable(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, loadFramework);
    return mt.list && mt.builtIn && (mt.service || mt.family) &&
           mt.subscribe && mt.unsubscribe && mt.start && mt.stop;
}

static int32_t identifier(io_service_t service, CFStringRef key) {
    if (!service) return 0;
    CFTypeRef value = IORegistryEntrySearchCFProperty(service, kIOServicePlane, key, NULL,
        kIORegistryIterateParents | kIORegistryIterateRecursively);
    if (!value) return 0;
    int32_t result = 0;
    if (CFGetTypeID(value) == CFNumberGetTypeID())
        CFNumberGetValue(value, kCFNumberSInt32Type, &result);
    CFRelease(value);
    return result;
}

static bool matchesRemote(CFTypeRef device, int32_t product) {
    if (mt.builtIn(device)) return false;
    io_service_t service = mt.service ? mt.service(device) : 0;
    int32_t vendor = identifier(service, CFSTR(kIOHIDVendorIDKey));
    int32_t pid = identifier(service, CFSTR(kIOHIDProductIDKey));
    if (vendor && vendor != 0x004c && vendor != 0x05ac) return false;
    if (pid && pid != product) return false;
    if (pid && vendor) return true;

    // Some BLE services omit the HID properties. Family 160 identifies the
    // first generation and 145 the clickpad. Never override a PID mismatch.
    int32_t family = 0;
    int32_t expected = product == 0x0266 || product == 0x026d ? 160 : 145;
    return mt.family && mt.family(device, &family) == 0 && family == expected;
}

const void *TBStart(int32_t product, TBCallback callback, uintptr_t token) {
    if ((product != 0x0266 && product != 0x026d && product != 0x0314 &&
         product != 0x0315 && product != 0x0316) || !callback || !token || !TBAvailable())
        return NULL;
    CFArrayRef devices = mt.list();
    if (!devices) return NULL;
    CFTypeRef active = NULL;
    for (CFIndex i = 0; i < CFArrayGetCount(devices); i++) {
        CFTypeRef device = CFArrayGetValueAtIndex(devices, i);
        if (!matchesRemote(device, product)) continue;
        mt.subscribe(device, callback, (void *)token);
        if (mt.start(device, 0) == 0) {
            active = CFRetain(device);
            break;
        }
        mt.unsubscribe(device, callback);
    }
    CFRelease(devices);
    return active;
}

bool TBConnected(const void *device) {
    if (!device) return false;
    io_service_t service = mt.service ? mt.service(device) : 0;
    // Older framework versions expose only a family ID. In that case,
    // defer to the HID removal callback rather than repeatedly reopening.
    return !service || IORegistryEntryInPlane(service, kIOServicePlane);
}

void TBStop(const void *device, TBCallback callback) {
    if (!device) return;
    mt.unsubscribe(device, callback);
    mt.stop(device);
    CFRelease(device);
}
