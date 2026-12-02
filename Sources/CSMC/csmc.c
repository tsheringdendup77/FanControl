#include "csmc.h"
#include <string.h>

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_INDEX 8
#define SMC_CMD_READ_KEYINFO 9

typedef struct { char major, minor, build, reserved[1]; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { uint32_t dataSize; uint32_t dataType; char dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key;
    SMCVers vers;
    SMCPLimit pLimitData;
    SMCKeyInfo keyInfo;
    char result;
    char status;
    char data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData;

static kern_return_t call(io_connect_t c, SMCKeyData *in, SMCKeyData *out) {
    size_t outSize = sizeof(SMCKeyData);
    kern_return_t r = IOConnectCallStructMethod(c, KERNEL_INDEX_SMC, in, sizeof(SMCKeyData), out, &outSize);
    if (r != kIOReturnSuccess) return r;
    if (out->result != 0) return kIOReturnError;
    return kIOReturnSuccess;
}

kern_return_t smc_open(io_connect_t *conn) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return kIOReturnNotFound;
    kern_return_t r = IOServiceOpen(svc, mach_task_self(), 0, conn);
    IOObjectRelease(svc);
    return r;
}

void smc_close(io_connect_t conn) { IOServiceClose(conn); }

static kern_return_t key_info(io_connect_t c, uint32_t key, SMCKeyInfo *info) {
    SMCKeyData in, out;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.key = key; in.data8 = SMC_CMD_READ_KEYINFO;
    kern_return_t r = call(c, &in, &out);
    if (r == kIOReturnSuccess) *info = out.keyInfo;
    return r;
}

kern_return_t smc_read(io_connect_t c, uint32_t key, SMCVal *val) {
    SMCKeyInfo info;
    kern_return_t r = key_info(c, key, &info);
    if (r != kIOReturnSuccess) return r;
    SMCKeyData in, out;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.key = key; in.keyInfo.dataSize = info.dataSize; in.data8 = SMC_CMD_READ_BYTES;
    r = call(c, &in, &out);
    if (r != kIOReturnSuccess) return r;
    memset(val, 0, sizeof *val);
    val->key = key; val->dataSize = info.dataSize; val->dataType = info.dataType;
    memcpy(val->bytes, out.bytes, info.dataSize > 32 ? 32 : info.dataSize);
    return kIOReturnSuccess;
}

kern_return_t smc_write(io_connect_t c, uint32_t key, const uint8_t *bytes, uint32_t size) {
    SMCKeyInfo info;
    kern_return_t r = key_info(c, key, &info);
    if (r != kIOReturnSuccess) return r;
    if (info.dataSize != size) return kIOReturnBadArgument;
    SMCKeyData in, out;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.key = key; in.data8 = SMC_CMD_WRITE_BYTES; in.keyInfo.dataSize = size;
    memcpy(in.bytes, bytes, size);
    return call(c, &in, &out);
}

uint32_t smc_key_count(io_connect_t c) {
    SMCVal v;
    if (smc_read(c, '#KEY', &v) != kIOReturnSuccess) return 0;
    return ((uint32_t)v.bytes[0] << 24) | ((uint32_t)v.bytes[1] << 16) | ((uint32_t)v.bytes[2] << 8) | v.bytes[3];
}

kern_return_t smc_key_at_index(io_connect_t c, uint32_t index, uint32_t *key) {
    SMCKeyData in, out;
    memset(&in, 0, sizeof in); memset(&out, 0, sizeof out);
    in.data8 = SMC_CMD_READ_INDEX; in.data32 = index;
    kern_return_t r = call(c, &in, &out);
    if (r == kIOReturnSuccess) *key = out.key;
    return r;
}
