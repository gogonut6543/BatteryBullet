#ifndef CSMCKIT_H
#define CSMCKIT_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>
#include <IOKit/IOKitLib.h>

typedef struct {
    char major;
    char minor;
    char build;
    char reserved[1];
    uint16_t release;
} BBSMCKeyData_vers_t;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpuPLimit;
    uint32_t gpuPLimit;
    uint32_t memPLimit;
} BBSMCKeyData_pLimitData_t;

typedef struct {
    uint32_t dataSize;
    uint32_t dataType;
    char dataAttributes;
} BBSMCKeyData_keyInfo_t;

typedef struct {
    uint32_t key;
    BBSMCKeyData_vers_t vers;
    BBSMCKeyData_pLimitData_t pLimitData;
    BBSMCKeyData_keyInfo_t keyInfo;
    char result;
    char status;
    char data8;
    uint32_t data32;
    uint8_t bytes[32];
} BBSMCKeyData_t;

typedef struct {
    uint32_t dataSize;
    char dataType[5];
    uint8_t dataAttributes;
    uint8_t bytes[32];
    int32_t kernReturn;
    int8_t smcResult;
} BBSMCReadResult;

typedef struct {
    bool exists;
    bool privilegeDenied;
    uint32_t dataSize;
    char dataType[5];
    uint8_t dataAttributes;
    int32_t infoKernReturn;
    int8_t infoSmcResult;
    int32_t readKernReturn;
    int8_t readSmcResult;
} BBSMCKeyProbe;

typedef struct {
    int32_t pid;
    uint64_t userTimeNs;
    uint64_t systemTimeNs;
    uint64_t physFootprintBytes;
    char name[64];
} BBProcUsageSample;

kern_return_t bb_smc_open(io_connect_t *conn);
void bb_smc_close(io_connect_t conn);
bool bb_smc_read_key(io_connect_t conn, const char *key4, BBSMCReadResult *out);
bool bb_smc_read_key_with_info(io_connect_t conn, const char *key4, uint32_t dataSize, const char dataType[5], uint8_t dataAttributes, BBSMCReadResult *out);
kern_return_t bb_smc_write_key(io_connect_t conn, const char *key4, const uint8_t *bytes, uint32_t size, int8_t *outResult);
bool bb_smc_key_exists(io_connect_t conn, const char *key4, uint32_t *outSize, char outType[5], uint8_t *outAttr, int32_t *outKR);
void bb_smc_probe_key(io_connect_t conn, const char *key4, BBSMCKeyProbe *out);

// MARK: macOS built-in charge limit (System Settings > Battery > Charge Limit)
//
// On macOS 27 the SMC charge-inhibit keys are locked even for root, so the only
// way to hold a charge limit without cycling the adapter is to drive macOS's own
// limiter. Every function returns false / -1 on failure and fills `err` (if given).

/// True when this Mac exposes the built-in charge limit service.
bool bb_native_limit_supported(void);
/// True when exact targets (below 80%, or not a multiple of 5) can be written. Root + macOS 27 only.
bool bb_native_limit_exact_supported(void);
/// Fills `outLimits` with the limits the system slider offers. Returns the count, or -1.
int bb_native_limit_available(int *outLimits, int maxCount);
/// Reads the slider's current limit and whether the limiter is switched on.
bool bb_native_limit_get(int *outLimit, bool *outEnabled, char *err, size_t errLen);
/// Sets the limit the same way the System Settings slider does (80-100 in 5% steps).
bool bb_native_limit_set(int limit, char *err, size_t errLen);
bool bb_native_limit_enable(char *err, size_t errLen);
bool bb_native_limit_disable(char *err, size_t errLen);
/// Root only: writes an exact target (1-99) to the limiter's own preferences and reloads it.
bool bb_native_limit_write_exact(int limit, char *err, size_t errLen);

/// Samples all accessible processes with accurate Mach timebase -> nanosecond conversion.
/// Caller must release *outSamples using bb_proc_free_samples().
size_t bb_proc_sample_all(BBProcUsageSample **outSamples);
void bb_proc_free_samples(BBProcUsageSample *samples);

// MARK: IOReport Energy Model dynamic reader (/usr/lib/libIOReport.dylib)

typedef struct BBIOReportSession *BBIOReportSessionRef;

typedef struct {
    bool valid;
    double elapsedSeconds;
    double cpuWatts;
    double gpuWatts;
    double aneWatts;
    double dramWatts;
    double dispWatts;
    bool hasLiveCPU;
    bool hasLiveGPU;
    bool hasLiveANE;
    bool hasLiveDRAM;
    double cumulativeCpuRatio;
    double cumulativeDramRatio;
    double cumulativeAneRatio;
} BBIOReportEnergySample;

BBIOReportSessionRef bb_ioreport_create(void);
void bb_ioreport_destroy(BBIOReportSessionRef session);
bool bb_ioreport_sample_delta(BBIOReportSessionRef session, uint32_t minColdWaitMs, BBIOReportEnergySample *out);

#endif
