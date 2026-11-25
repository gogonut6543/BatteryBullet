#import "CSMCKit.h"
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <mach/mach_time.h>
#import <math.h>
#import <pthread.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

typedef CFDictionaryRef (*bb_ior_copy_group_fn)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
typedef void *(*bb_ior_create_sub_fn)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
typedef CFDictionaryRef (*bb_ior_create_samples_fn)(void *, CFMutableDictionaryRef, CFTypeRef);
typedef CFDictionaryRef (*bb_ior_create_delta_fn)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
typedef void (*bb_ior_iterate_fn)(CFDictionaryRef, int (^)(CFDictionaryRef));
typedef CFStringRef (*bb_ior_get_str_fn)(CFDictionaryRef);
typedef int64_t (*bb_ior_get_int_fn)(CFDictionaryRef, int32_t);
typedef int32_t (*bb_ior_get_fmt_fn)(CFDictionaryRef);

struct BBIOReportSession {
    pthread_mutex_t lock;
    void *dylibHandle;
    void *subscription;
    CFMutableDictionaryRef subChannels;
    CFDictionaryRef lastSample;
    uint64_t lastMachTime;
    mach_timebase_info_data_t timebase;

    bb_ior_create_samples_fn createSamples;
    bb_ior_create_delta_fn createDelta;
    bb_ior_iterate_fn iterate;
    bb_ior_get_str_fn getName;
    bb_ior_get_str_fn getUnit;
    bb_ior_get_int_fn getInt;
    bb_ior_get_fmt_fn getFormat;
};

static double bb_ior_unit_scale(const char *unit) {
    if (!unit || unit[0] == '\0') return 1e-3; // Default Energy Model unit: mJ
    if (strcmp(unit, "nJ") == 0) return 1e-9;
    if (strcmp(unit, "uJ") == 0) return 1e-6;
    if (strcmp(unit, "mJ") == 0) return 1e-3;
    if (strcmp(unit, "J") == 0) return 1.0;
    return 1e-3;
}

static double bb_ior_elapsed_sec(uint64_t t1, uint64_t t2, const mach_timebase_info_data_t *tb) {
    if (t2 <= t1 || tb->denom == 0) return 0.0;
    __uint128_t dtNs = ((__uint128_t)(t2 - t1) * (__uint128_t)tb->numer) / (__uint128_t)tb->denom;
    return (double)dtNs / 1e9;
}

BBIOReportSessionRef bb_ioreport_create(void) {
    void *handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!handle) return NULL;

    bb_ior_copy_group_fn copyGroup = (bb_ior_copy_group_fn)dlsym(handle, "IOReportCopyChannelsInGroup");
    bb_ior_create_sub_fn createSub = (bb_ior_create_sub_fn)dlsym(handle, "IOReportCreateSubscription");
    bb_ior_create_samples_fn createSamples = (bb_ior_create_samples_fn)dlsym(handle, "IOReportCreateSamples");
    bb_ior_create_delta_fn createDelta = (bb_ior_create_delta_fn)dlsym(handle, "IOReportCreateSamplesDelta");
    bb_ior_iterate_fn iterate = (bb_ior_iterate_fn)dlsym(handle, "IOReportIterate");
    bb_ior_get_str_fn getName = (bb_ior_get_str_fn)dlsym(handle, "IOReportChannelGetChannelName");
    bb_ior_get_str_fn getUnit = (bb_ior_get_str_fn)dlsym(handle, "IOReportChannelGetUnitLabel");
    bb_ior_get_int_fn getInt = (bb_ior_get_int_fn)dlsym(handle, "IOReportSimpleGetIntegerValue");
    bb_ior_get_fmt_fn getFormat = (bb_ior_get_fmt_fn)dlsym(handle, "IOReportChannelGetFormat");

    if (!copyGroup || !createSub || !createSamples || !createDelta || !iterate || !getName || !getInt) {
        dlclose(handle);
        return NULL;
    }

    CFDictionaryRef raw = copyGroup(CFSTR("Energy Model"), NULL, 0, 0, 0);
    if (!raw) {
        dlclose(handle);
        return NULL;
    }

    CFMutableDictionaryRef channels = CFDictionaryCreateMutableCopy(kCFAllocatorDefault, 0, raw);
    CFRelease(raw);
    if (!channels) {
        dlclose(handle);
        return NULL;
    }

    CFMutableDictionaryRef subChannels = NULL;
    void *sub = createSub(NULL, channels, &subChannels, 0, NULL);
    CFRelease(channels);
    if (!sub || !subChannels) {
        if (subChannels) CFRelease(subChannels);
        dlclose(handle);
        return NULL;
    }

    struct BBIOReportSession *s = (struct BBIOReportSession *)calloc(1, sizeof(struct BBIOReportSession));
    if (!s) {
        CFRelease(subChannels);
        dlclose(handle);
        return NULL;
    }

    pthread_mutex_init(&s->lock, NULL);
    s->dylibHandle = handle;
    s->subscription = sub;
    s->subChannels = subChannels;
    s->lastSample = NULL;
    s->lastMachTime = 0;
    mach_timebase_info(&s->timebase);
    s->createSamples = createSamples;
    s->createDelta = createDelta;
    s->iterate = iterate;
    s->getName = getName;
    s->getUnit = getUnit;
    s->getInt = getInt;
    s->getFormat = getFormat;
    return s;
}

void bb_ioreport_destroy(BBIOReportSessionRef session) {
    if (!session) return;
    pthread_mutex_lock(&session->lock);
    if (session->lastSample) {
        CFRelease(session->lastSample);
        session->lastSample = NULL;
    }
    if (session->subChannels) {
        CFRelease(session->subChannels);
        session->subChannels = NULL;
    }
    if (session->subscription) {
        CFRelease((CFTypeRef)session->subscription);
        session->subscription = NULL;
    }
    void *handle = session->dylibHandle;
    session->dylibHandle = NULL;
    pthread_mutex_unlock(&session->lock);
    pthread_mutex_destroy(&session->lock);
    free(session);
    if (handle) dlclose(handle);
}

bool bb_ioreport_sample_delta(BBIOReportSessionRef session, uint32_t minColdWaitMs, BBIOReportEnergySample *out) {
    if (!session || !out) return false;
    memset(out, 0, sizeof(*out));

    pthread_mutex_lock(&session->lock);

    if (!session->subscription || !session->subChannels) {
        pthread_mutex_unlock(&session->lock);
        return false;
    }

    uint64_t nowMach = mach_absolute_time();
    double elapsed = session->lastSample ? bb_ior_elapsed_sec(session->lastMachTime, nowMach, &session->timebase) : 0.0;

    if (!session->lastSample || elapsed < 0.08) {
        if (!session->lastSample) {
            session->lastSample = session->createSamples(session->subscription, session->subChannels, NULL);
            session->lastMachTime = mach_absolute_time();
        }
        uint32_t waitMs = minColdWaitMs > 0 ? minColdWaitMs : 150;
        if (waitMs > 1000) waitMs = 1000;
        usleep((useconds_t)(waitMs * 1000));
        nowMach = mach_absolute_time();
        elapsed = bb_ior_elapsed_sec(session->lastMachTime, nowMach, &session->timebase);
    }

    if (!session->lastSample || elapsed <= 0.01) {
        pthread_mutex_unlock(&session->lock);
        return false;
    }

    CFDictionaryRef current = session->createSamples(session->subscription, session->subChannels, NULL);
    if (!current) {
        pthread_mutex_unlock(&session->lock);
        return false;
    }

    CFDictionaryRef delta = session->createDelta(session->lastSample, current, NULL);

    // Swap baseline immediately so subsequent polls have zero sleep
    CFRelease(session->lastSample);
    session->lastSample = current;
    session->lastMachTime = nowMach;

    if (!delta) {
        pthread_mutex_unlock(&session->lock);
        return false;
    }

    __block double cpuEnergyJ = 0.0;
    __block bool hasCpuTotalCh = false;
    __block double ecpuPcpuJ = 0.0;
    __block bool hasEcpuPcpuCh = false;
    __block double perCoreCpuJ = 0.0;
    __block double gpuFineJ = 0.0;
    __block double gpuCoarseJ = 0.0;
    __block double aneJ = 0.0;
    __block double dramJ = 0.0;
    __block double dcsJ = 0.0;
    __block double dispJ = 0.0;

    session->iterate(delta, ^int(CFDictionaryRef ch) {
        if (session->getFormat && session->getFormat(ch) != 1) return 0;
        CFStringRef nameRef = session->getName(ch);
        if (!nameRef) return 0;
        char name[128] = {0};
        if (!CFStringGetCString(nameRef, name, sizeof(name), kCFStringEncodingUTF8)) return 0;

        int64_t rawVal = session->getInt(ch, 0);
        if (rawVal <= 0) return 0;

        char unit[32] = {0};
        if (session->getUnit) {
            CFStringRef unitRef = session->getUnit(ch);
            if (unitRef) CFStringGetCString(unitRef, unit, sizeof(unit), kCFStringEncodingUTF8);
        }
        double joules = (double)rawVal * bb_ior_unit_scale(unit);

        if (strcmp(name, "CPU Energy") == 0) {
            cpuEnergyJ += joules;
            hasCpuTotalCh = true;
        } else if (strcmp(name, "ECPU") == 0 || strcmp(name, "PCPU") == 0) {
            ecpuPcpuJ += joules;
            hasEcpuPcpuCh = true;
        } else if ((strncmp(name, "ECPU", 4) == 0 || strncmp(name, "PCPU", 4) == 0) &&
                   strstr(name, "DTL") == NULL && strstr(name, "SRAM") == NULL) {
            perCoreCpuJ += joules;
        } else if (strcmp(name, "GPU Energy") == 0) {
            gpuFineJ += joules;
        } else if (strcmp(name, "GPU") == 0 || strcmp(name, "GPU0") == 0) {
            gpuCoarseJ += joules;
        } else if (strcmp(name, "ANE") == 0 || strncmp(name, "ANE0", 4) == 0) {
            aneJ += joules;
        } else if (strcmp(name, "DRAM") == 0) {
            dramJ += joules;
        } else if (strcmp(name, "DCS") == 0) {
            dcsJ += joules;
        } else if (strcmp(name, "DISP") == 0 || strcmp(name, "DISPEXT") == 0) {
            dispJ += joules;
        }
        return 0;
    });

    // Also inspect cumulative lifetime Energy Model proportions from `current` (for M5 between-flush fusion)
    __block double cumCpuJ = 0.0;
    __block double cumDramJ = 0.0;
    __block double cumAneJ = 0.0;
    session->iterate(current, ^int(CFDictionaryRef ch) {
        if (session->getFormat && session->getFormat(ch) != 1) return 0;
        CFStringRef nameRef = session->getName(ch);
        if (!nameRef) return 0;
        char name[128] = {0};
        if (!CFStringGetCString(nameRef, name, sizeof(name), kCFStringEncodingUTF8)) return 0;
        int64_t rawVal = session->getInt(ch, 0);
        if (rawVal <= 0) return 0;
        char unit[32] = {0};
        if (session->getUnit) {
            CFStringRef unitRef = session->getUnit(ch);
            if (unitRef) CFStringGetCString(unitRef, unit, sizeof(unit), kCFStringEncodingUTF8);
        }
        double joules = (double)rawVal * bb_ior_unit_scale(unit);
        if (strcmp(name, "CPU Energy") == 0) cumCpuJ += joules;
        else if (strcmp(name, "DRAM") == 0) cumDramJ += joules;
        else if (strcmp(name, "ANE") == 0) cumAneJ += joules;
        return 0;
    });

    CFRelease(delta);
    pthread_mutex_unlock(&session->lock);

    double chosenCpuJ = hasCpuTotalCh ? cpuEnergyJ : (hasEcpuPcpuCh ? ecpuPcpuJ : perCoreCpuJ);
    double chosenGpuJ = gpuFineJ > 0.0 ? gpuFineJ : gpuCoarseJ;
    double chosenDramJ = dramJ > 0.0 ? dramJ : dcsJ;

    out->valid = true;
    out->elapsedSeconds = elapsed;
    out->cpuWatts = chosenCpuJ / elapsed;
    out->gpuWatts = chosenGpuJ / elapsed;
    out->aneWatts = aneJ / elapsed;
    out->dramWatts = chosenDramJ / elapsed;
    out->dispWatts = dispJ / elapsed;
    out->hasLiveCPU = chosenCpuJ > 0.0;
    out->hasLiveGPU = chosenGpuJ > 0.0;
    out->hasLiveANE = aneJ > 0.0;
    out->hasLiveDRAM = chosenDramJ > 0.0;

    double cumSum = cumCpuJ + cumDramJ + cumAneJ;
    if (cumSum > 0.0) {
        out->cumulativeCpuRatio = cumCpuJ / cumSum;
        out->cumulativeDramRatio = cumDramJ / cumSum;
        out->cumulativeAneRatio = cumAneJ / cumSum;
    } else {
        out->cumulativeCpuRatio = 0.88;
        out->cumulativeDramRatio = 0.11;
        out->cumulativeAneRatio = 0.01;
    }

    return true;
}
