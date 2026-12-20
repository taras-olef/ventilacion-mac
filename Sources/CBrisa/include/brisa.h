#ifndef BRISA_H
#define BRISA_H

#include <stdint.h>

// ---------------------------------------------------------------------------
// AppleSMC user-client parameter block.
//
// Passed to IOConnectCallStructMethod(selector 2 = "handle YPC event").
// Declared in C so the compiler guarantees the exact 80-byte layout the
// kernel driver expects (Swift does not add C tail padding to nested structs).
// ---------------------------------------------------------------------------

typedef struct {
    uint8_t  major;
    uint8_t  minor;
    uint8_t  build;
    uint8_t  reserved;
    uint16_t release;
} BrisaSMCVersion;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} BrisaSMCPLimitData;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t  dataAttributes;
} BrisaSMCKeyInfo;

typedef struct {
    uint32_t           key;
    BrisaSMCVersion    vers;
    BrisaSMCPLimitData pLimitData;
    BrisaSMCKeyInfo    keyInfo;
    uint8_t            result;
    uint8_t            status;
    uint8_t            data8;
    uint32_t           data32;
    uint8_t            bytes[32];
} BrisaSMCParam;

_Static_assert(sizeof(BrisaSMCParam) == 80, "AppleSMC parameter block must be 80 bytes");

enum {
    BRISA_SMC_KERNEL_INDEX   = 2,  // IOConnectCallStructMethod selector
    BRISA_SMC_READ_BYTES     = 5,
    BRISA_SMC_WRITE_BYTES    = 6,
    BRISA_SMC_READ_INDEX     = 8,
    BRISA_SMC_READ_KEYINFO   = 9,
};

// ---------------------------------------------------------------------------
// Apple Silicon temperature sensors exposed through the HID event system.
// ---------------------------------------------------------------------------

typedef struct {
    char   name[64];
    double celsius;
} BrisaHIDSensor;

/// Fills `out` with up to `capacity` temperature sensors. Returns the count.
int brisa_hid_read_temperatures(BrisaHIDSensor *out, int capacity);

#endif
