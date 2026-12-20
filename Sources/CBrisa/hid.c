// Reads Apple Silicon temperature sensors through the (private) HID event
// system API, the same mechanism used by `powermetrics`-style tools and by
// open-source monitors such as Stats and MenuMeters.

#include "brisa.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <string.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
#ifdef __LP64__
typedef double BrisaIOHIDFloat;
#else
typedef float BrisaIOHIDFloat;
#endif

// Private symbols exported by IOKit.framework.
IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timestamp);
CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef property);
BrisaIOHIDFloat IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

#define BRISA_HID_PAGE_APPLE_VENDOR       0xff00
#define BRISA_HID_USAGE_TEMPERATURE       5
#define BRISA_HID_EVENT_TYPE_TEMPERATURE  15
#define BRISA_HID_FIELD_BASE(type)        ((type) << 16)

static IOHIDEventSystemClientRef brisa_client = NULL;

static IOHIDEventSystemClientRef brisa_hid_client(void) {
    if (brisa_client) return brisa_client;

    IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (!client) return NULL;

    int page = BRISA_HID_PAGE_APPLE_VENDOR;
    int usage = BRISA_HID_USAGE_TEMPERATURE;
    CFNumberRef pageNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &page);
    CFNumberRef usageNumber = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &usage);
    const void *keys[] = { CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage") };
    const void *values[] = { pageNumber, usageNumber };
    CFDictionaryRef matching = CFDictionaryCreate(kCFAllocatorDefault, keys, values, 2,
                                                  &kCFTypeDictionaryKeyCallBacks,
                                                  &kCFTypeDictionaryValueCallBacks);
    IOHIDEventSystemClientSetMatching(client, matching);
    CFRelease(matching);
    CFRelease(pageNumber);
    CFRelease(usageNumber);

    brisa_client = client;
    return client;
}

int brisa_hid_read_temperatures(BrisaHIDSensor *out, int capacity) {
    if (!out || capacity <= 0) return 0;
    IOHIDEventSystemClientRef client = brisa_hid_client();
    if (!client) return 0;

    CFArrayRef services = IOHIDEventSystemClientCopyServices(client);
    if (!services) return 0;

    int count = 0;
    CFIndex total = CFArrayGetCount(services);
    for (CFIndex i = 0; i < total && count < capacity; i++) {
        IOHIDServiceClientRef service = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services, i);
        if (!service) continue;

        CFTypeRef name = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
        IOHIDEventRef event = IOHIDServiceClientCopyEvent(service, BRISA_HID_EVENT_TYPE_TEMPERATURE, 0, 0);

        if (name && event && CFGetTypeID(name) == CFStringGetTypeID()) {
            BrisaHIDSensor *slot = &out[count];
            memset(slot, 0, sizeof(*slot));
            if (CFStringGetCString((CFStringRef)name, slot->name, sizeof(slot->name), kCFStringEncodingUTF8)) {
                slot->celsius = (double)IOHIDEventGetFloatValue(event, BRISA_HID_FIELD_BASE(BRISA_HID_EVENT_TYPE_TEMPERATURE));
                count++;
            }
        }
        if (event) CFRelease((CFTypeRef)event);
        if (name) CFRelease(name);
    }
    CFRelease(services);
    return count;
}
