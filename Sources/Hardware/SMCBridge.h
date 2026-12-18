// C layout for the AppleSMC user-client parameter block.
// Declared in C (not Swift) so the struct layout is guaranteed to match the kernel's (80 bytes).
#ifndef PLATEAU_SMC_BRIDGE_H
#define PLATEAU_SMC_BRIDGE_H

#include <stdint.h>

typedef struct {
    uint8_t  major;
    uint8_t  minor;
    uint8_t  build;
    uint8_t  reserved;
    uint16_t release;
} PlateauSMCVersion;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} PlateauSMCPLimitData;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    uint8_t  dataAttributes;
} PlateauSMCKeyInfo;

typedef struct {
    uint32_t             key;
    PlateauSMCVersion    vers;
    PlateauSMCPLimitData pLimitData;
    PlateauSMCKeyInfo    keyInfo;
    uint8_t              result;
    uint8_t              status;
    uint8_t              data8;
    uint32_t             data32;
    uint8_t              bytes[32];
} PlateauSMCParam;

#endif
