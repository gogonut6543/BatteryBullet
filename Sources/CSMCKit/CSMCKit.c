#include "CSMCKit.h"
#include <string.h>
#include <stdlib.h>
#include <libproc.h>
#include <sys/resource.h>
#include <mach/mach_time.h>

static uint32_t bb_fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) |
           ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8)  |
           ((uint32_t)(uint8_t)s[3]);
}

static void bb_to_fourcc(uint32_t v, char out[5]) {
    out[0] = (char)((v >> 24) & 0xff);
    out[1] = (char)((v >> 16) & 0xff);
    out[2] = (char)((v >> 8) & 0xff);
    out[3] = (char)(v & 0xff);
    out[4] = '\0';
}

kern_return_t bb_smc_open(io_connect_t *conn) {
    if (!conn) return kIOReturnBadArgument;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return kIOReturnNotFound;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, conn);
    IOObjectRelease(service);
    return kr;
}

void bb_smc_close(io_connect_t conn) {
    if (conn) IOServiceClose(conn);
}

bool bb_smc_key_exists(io_connect_t conn, const char *key4, uint32_t *outSize, char outType[5], uint8_t *outAttr, int32_t *outKR) {
    if (!conn || !key4 || strlen(key4) != 4) return false;
    BBSMCKeyData_t inData;
    BBSMCKeyData_t outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));
    inData.key = bb_fourcc(key4);
    inData.data8 = 9; // kSMCGetKeyInfo
    size_t outSizeBytes = sizeof(outData);
    kern_return_t kr = IOConnectCallStructMethod(conn, 2, &inData, sizeof(inData), &outData, &outSizeBytes);
    if (outKR) *outKR = kr;
    if (kr != kIOReturnSuccess || outData.result != 0) return false;
    if (outSize) *outSize = outData.keyInfo.dataSize;
    if (outType) bb_to_fourcc(outData.keyInfo.dataType, outType);
    if (outAttr) *outAttr = (uint8_t)outData.keyInfo.dataAttributes;
    return true;
}

void bb_smc_probe_key(io_connect_t conn, const char *key4, BBSMCKeyProbe *out) {
    if (!out) return;
    memset(out, 0, sizeof(*out));
    if (!conn || !key4 || strlen(key4) != 4) {
        out->infoKernReturn = kIOReturnBadArgument;
        return;
    }

    BBSMCKeyData_t inData;
    BBSMCKeyData_t outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));
    inData.key = bb_fourcc(key4);
    inData.data8 = 9; // kSMCGetKeyInfo
    size_t outSizeBytes = sizeof(outData);
    kern_return_t kr = IOConnectCallStructMethod(conn, 2, &inData, sizeof(inData), &outData, &outSizeBytes);
    out->infoKernReturn = kr;
    out->infoSmcResult = outData.result;

    if (kr == kIOReturnNotPrivileged) {
        // Key exists in kernel ACL table but requires root privilege even for info.
        out->exists = true;
        out->privilegeDenied = true;
        return;
    }
    if (kr != kIOReturnSuccess || outData.result != 0) {
        out->exists = false;
        return;
    }

    out->exists = true;
    out->dataSize = outData.keyInfo.dataSize;
    bb_to_fourcc(outData.keyInfo.dataType, out->dataType);
    out->dataAttributes = (uint8_t)outData.keyInfo.dataAttributes;

    // Also probe read privilege (strictly read-only)
    if (out->dataSize > 0 && out->dataSize <= 32) {
        BBSMCKeyData_t readIn;
        BBSMCKeyData_t readOut;
        memset(&readIn, 0, sizeof(readIn));
        memset(&readOut, 0, sizeof(readOut));
        readIn.key = bb_fourcc(key4);
        readIn.keyInfo.dataSize = out->dataSize;
        readIn.data8 = 5; // kSMCReadKey
        size_t readOutSize = sizeof(readOut);
        kern_return_t rkr = IOConnectCallStructMethod(conn, 2, &readIn, sizeof(readIn), &readOut, &readOutSize);
        out->readKernReturn = rkr;
        out->readSmcResult = readOut.result;
        if (rkr == kIOReturnNotPrivileged) {
            out->privilegeDenied = true;
        }
    }
}

bool bb_smc_read_key_with_info(io_connect_t conn, const char *key4, uint32_t dataSize, const char dataType[5], uint8_t dataAttributes, BBSMCReadResult *out) {
    if (!conn || !key4 || strlen(key4) != 4 || !out || dataSize == 0 || dataSize > 32) return false;
    memset(out, 0, sizeof(*out));
    out->dataSize = dataSize;
    if (dataType) {
        memcpy(out->dataType, dataType, 4);
        out->dataType[4] = '\0';
    }
    out->dataAttributes = dataAttributes;

    BBSMCKeyData_t inData;
    BBSMCKeyData_t outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));
    inData.key = bb_fourcc(key4);
    inData.keyInfo.dataSize = dataSize;
    inData.data8 = 5; // kSMCReadKey
    size_t outSizeBytes = sizeof(outData);
    kern_return_t kr = IOConnectCallStructMethod(conn, 2, &inData, sizeof(inData), &outData, &outSizeBytes);
    out->kernReturn = kr;
    out->smcResult = outData.result;
    if (kr != kIOReturnSuccess || outData.result != 0) return false;
    memcpy(out->bytes, outData.bytes, dataSize);
    return true;
}

bool bb_smc_read_key(io_connect_t conn, const char *key4, BBSMCReadResult *out) {
    if (!conn || !key4 || strlen(key4) != 4 || !out) return false;
    memset(out, 0, sizeof(*out));
    uint32_t sz = 0;
    int32_t krInfo = 0;
    char dtype[5] = {0};
    uint8_t attr = 0;
    if (!bb_smc_key_exists(conn, key4, &sz, dtype, &attr, &krInfo)) {
        out->kernReturn = krInfo;
        return false;
    }
    return bb_smc_read_key_with_info(conn, key4, sz, dtype, attr, out);
}

kern_return_t bb_smc_write_key(io_connect_t conn, const char *key4, const uint8_t *bytes, uint32_t size, int8_t *outResult) {
    if (!conn || !key4 || strlen(key4) != 4 || !bytes || size == 0 || size > 32) return kIOReturnBadArgument;
    BBSMCKeyData_t inData;
    BBSMCKeyData_t outData;
    memset(&inData, 0, sizeof(inData));
    memset(&outData, 0, sizeof(outData));
    inData.key = bb_fourcc(key4);
    inData.keyInfo.dataSize = size;
    inData.data8 = 6; // kSMCWriteKey
    memcpy(inData.bytes, bytes, size);
    size_t outSizeBytes = sizeof(outData);
    kern_return_t kr = IOConnectCallStructMethod(conn, 2, &inData, sizeof(inData), &outData, &outSizeBytes);
    if (outResult) *outResult = outData.result;
    return kr;
}

static uint64_t bb_mach_ticks_to_ns(uint64_t ticks, const mach_timebase_info_data_t *tb) {
    if (tb->denom == 0) return ticks;
    if (tb->numer == tb->denom) return ticks;
    // Use 128-bit arithmetic to avoid overflow on long-running processes
    __uint128_t scaled = ((__uint128_t)ticks * (__uint128_t)tb->numer) / (__uint128_t)tb->denom;
    return (uint64_t)scaled;
}

size_t bb_proc_sample_all(BBProcUsageSample **outSamples) {
    if (!outSamples) return 0;
    *outSamples = NULL;

    int estimatedBytes = proc_listallpids(NULL, 0);
    if (estimatedBytes <= 0) return 0;

    // Allocate with extra headroom for newly spawned processes
    int capacityPids = (estimatedBytes / (int)sizeof(pid_t)) + 128;
    pid_t *pids = (pid_t *)calloc((size_t)capacityPids, sizeof(pid_t));
    if (!pids) return 0;

    int actualBytes = proc_listallpids(pids, capacityPids * (int)sizeof(pid_t));
    if (actualBytes <= 0) {
        free(pids);
        return 0;
    }

    int pidCount = actualBytes / (int)sizeof(pid_t);
    if (pidCount > capacityPids) pidCount = capacityPids;

    BBProcUsageSample *samples = (BBProcUsageSample *)calloc((size_t)pidCount, sizeof(BBProcUsageSample));
    if (!samples) {
        free(pids);
        return 0;
    }

    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);

    size_t validCount = 0;
    for (int i = 0; i < pidCount; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;

        struct rusage_info_v4 ru;
        memset(&ru, 0, sizeof(ru));
        if (proc_pid_rusage(pid, RUSAGE_INFO_V4, (rusage_info_t *)&ru) != 0) {
            continue;
        }

        BBProcUsageSample *s = &samples[validCount];
        s->pid = (int32_t)pid;
        s->userTimeNs = bb_mach_ticks_to_ns(ru.ri_user_time, &tb);
        s->systemTimeNs = bb_mach_ticks_to_ns(ru.ri_system_time, &tb);
        s->physFootprintBytes = ru.ri_phys_footprint;

        memset(s->name, 0, sizeof(s->name));
        char pathBuf[PROC_PIDPATHINFO_MAXSIZE];
        int pathLen = proc_pidpath(pid, pathBuf, sizeof(pathBuf));
        if (pathLen > 0) {
            const char *base = strrchr(pathBuf, '/');
            const char *src = base ? (base + 1) : pathBuf;
            strncpy(s->name, src, sizeof(s->name) - 1);
        } else {
            proc_name(pid, s->name, (uint32_t)(sizeof(s->name) - 1));
        }
        validCount++;
    }

    free(pids);
    *outSamples = samples;
    return validCount;
}

void bb_proc_free_samples(BBProcUsageSample *samples) {
    if (samples) free(samples);
}
