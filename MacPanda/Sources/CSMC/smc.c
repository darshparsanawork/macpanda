// AppleSMC user-client protocol. The struct layout must match the kernel's exactly (80 bytes);
// it's the same one used by smcFanControl, AlDente and batt (via gosmc).
#include "csmc.h"
#include <IOKit/IOKitLib.h>
#include <string.h>

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_KEYINFO 9

typedef struct { char major, minor, build, reserved[1]; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { uint32_t dataSize, dataType; char dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key; SMCVers vers; SMCPLimit pLimitData; SMCKeyInfo keyInfo;
    char result, status, data8; uint32_t data32; uint8_t bytes[32];
} SMCKeyData;

_Static_assert(sizeof(SMCKeyData) == 80, "SMCKeyData must be 80 bytes");

static io_connect_t conn = 0;

static uint32_t code(const char *k) {
    return ((uint32_t)k[0] << 24) | ((uint32_t)k[1] << 16) | ((uint32_t)k[2] << 8) | (uint32_t)k[3];
}

static int call(SMCKeyData *in, SMCKeyData *out) {
    size_t outSize = sizeof(SMCKeyData);
    memset(out, 0, sizeof(SMCKeyData));
    kern_return_t r = IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, in, sizeof(SMCKeyData), out, &outSize);
    return (r == KERN_SUCCESS && out->result == 0) ? 0 : -1;
}

int smc_open(void) {
    if (conn) return 0;
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return -1;
    kern_return_t r = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    return r == KERN_SUCCESS ? 0 : -1;
}

void smc_close(void) {
    if (conn) { IOServiceClose(conn); conn = 0; }
}

int smc_key_size(const char *key) {
    if (!conn || strlen(key) != 4) return -1;
    SMCKeyData in = {0}, out;
    in.key = code(key);
    in.data8 = SMC_CMD_READ_KEYINFO;
    if (call(&in, &out) != 0 || out.keyInfo.dataSize == 0 || out.keyInfo.dataSize > 32) return -1;
    return (int)out.keyInfo.dataSize;
}

int smc_read(const char *key, uint8_t *dst, int len) {
    int size = smc_key_size(key);
    if (size < 0) return -1;
    SMCKeyData in = {0}, out;
    in.key = code(key);
    in.keyInfo.dataSize = (uint32_t)size;
    in.data8 = SMC_CMD_READ_BYTES;
    if (call(&in, &out) != 0) return -1;
    int n = size < len ? size : len;
    memcpy(dst, out.bytes, (size_t)n);
    return n;
}

int smc_write(const char *key, const uint8_t *src, int len) {
    int size = smc_key_size(key);
    if (size < 0 || size != len) return -1;
    SMCKeyData in = {0}, out;
    in.key = code(key);
    in.keyInfo.dataSize = (uint32_t)size;
    in.data8 = SMC_CMD_WRITE_BYTES;
    memcpy(in.bytes, src, (size_t)len);
    return call(&in, &out);
}
