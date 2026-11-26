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

    // Cached last output for rapid sub-80ms calls (zero sleep, zero churn)
    bool hasCachedDelta;
    BBIOReportEnergySample cachedDelta;

    // Cached cumulative energy proportions (refreshed at most once per 60s)
    uint64_t lastCumRatioMachTime;
    double cachedCumCpuRatio;
    double cachedCumDramRatio;
    double cachedCumAneRatio;

    bb_ior_create_samples_fn createSamples;
    bb_ior_create_delta_fn createDelta;
    bb_ior_iterate_fn iterate;
    bb_ior_get_str_fn getName;
    bb_ior_get_str_fn getUnit;
    bb_ior_get_int_fn getInt;
    bb_ior_get_fmt_fn getFormat;
};

static double bb_ior_unit_scale(const char *unit) {
    if (!unit || unit[0] == '\0') return 1e-3;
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

static void bb_ior_refresh_cum_ratios_locked(struct BBIOReportSession *session, CFDictionaryRef sample, uint64_t nowMach) {
    if (!sample) return;
    if (session->lastCumRatioMachTime != 0) {
        double since = bb_ior_elapsed_sec(session->lastCumRatioMachTime, nowMach, &session->timebase);
        if (since < 60.0) return;
    }

    __block double cumCpuJ = 0.0;
    __block double cumDramJ = 0.0;
    __block double cumAneJ = 0.0;
    session->iterate(sample, ^int(CFDictionaryRef ch) {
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

    double cumSum = cumCpuJ + cumDramJ + cumAneJ;
    if (cumSum > 0.0) {
        session->cachedCumCpuRatio = cumCpuJ / cumSum;
        session->cachedCumDramRatio = cumDramJ / cumSum;
        session->cachedCumAneRatio = cumAneJ / cumSum;
    }
    session->lastCumRatioMachTime = nowMach;
}

BBIOReportSessionRef bb_ioreport_create(void) {
    @autoreleasepool {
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
            CFRelease((CFTypeRef)sub);
            dlclose(handle);
            return NULL;
        }

        pthread_mutex_init(&s->lock, NULL);
        s->dylibHandle = handle;
        s->subscription = sub;
        s->subChannels = subChannels;
        s->lastSample = NULL;
        s->lastMachTime = 0;
        s->hasCachedDelta = false;
        s->lastCumRatioMachTime = 0;
        s->cachedCumCpuRatio = 0.88;
        s->cachedCumDramRatio = 0.11;
        s->cachedCumAneRatio = 0.01;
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
}

void bb_ioreport_destroy(BBIOReportSessionRef session) {
    if (!session) return;
    @autoreleasepool {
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
}

bool bb_ioreport_sample_delta(BBIOReportSessionRef session, uint32_t minColdWaitMs, BBIOReportEnergySample *out) {
    if (!session || !out) return false;
    memset(out, 0, sizeof(*out));

    @autoreleasepool {
        pthread_mutex_lock(&session->lock);

        if (!session->subscription || !session->subChannels) {
            pthread_mutex_unlock(&session->lock);
            return false;
        }

        uint64_t nowMach = mach_absolute_time();

        // Cold start (very first call only): take baseline; sleep ONLY if caller explicitly passed minColdWaitMs > 0
        if (!session->lastSample) {
            session->lastSample = session->createSamples(session->subscription, session->subChannels, NULL);
            session->lastMachTime = mach_absolute_time();
            if (!session->lastSample) {
                pthread_mutex_unlock(&session->lock);
                return false;
            }
            bb_ior_refresh_cum_ratios_locked(session, session->lastSample, session->lastMachTime);

            if (minColdWaitMs == 0) {
                // Non-blocking seed: return ratios immediately; next poll computes live delta with 0 blocking!
                out->valid = true;
                out->elapsedSeconds = 0.0;
                out->cumulativeCpuRatio = session->cachedCumCpuRatio;
                out->cumulativeDramRatio = session->cachedCumDramRatio;
                out->cumulativeAneRatio = session->cachedCumAneRatio;
                session->cachedDelta = *out;
                session->hasCachedDelta = true;
                pthread_mutex_unlock(&session->lock);
                return true;
            }

            uint32_t waitMs = minColdWaitMs > 250 ? 250 : minColdWaitMs;
            usleep((useconds_t)(waitMs * 1000));
            nowMach = mach_absolute_time();
        }

        double elapsed = bb_ior_elapsed_sec(session->lastMachTime, nowMach, &session->timebase);

        // Warm call within 45ms: NEVER sleep! Return cached sample immediately (0 blocking, 0 allocations).
        // Note: cold 60ms seed cleanly passes this threshold to capture live IOReport GPU/CPU delta on first call.
        if (elapsed < 0.045) {
            if (session->hasCachedDelta) {
                *out = session->cachedDelta;
                pthread_mutex_unlock(&session->lock);
                return true;
            }
            out->valid = true;
            out->cumulativeCpuRatio = session->cachedCumCpuRatio;
            out->cumulativeDramRatio = session->cachedCumDramRatio;
            out->cumulativeAneRatio = session->cachedCumAneRatio;
            pthread_mutex_unlock(&session->lock);
            return true;
        }

        CFDictionaryRef current = session->createSamples(session->subscription, session->subChannels, NULL);
        if (!current) {
            pthread_mutex_unlock(&session->lock);
            return false;
        }

        CFDictionaryRef delta = session->createDelta(session->lastSample, current, NULL);

        // Refresh cumulative ratios at most once per 60s
        bb_ior_refresh_cum_ratios_locked(session, current, nowMach);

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

        CFRelease(delta);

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
        out->cumulativeCpuRatio = session->cachedCumCpuRatio;
        out->cumulativeDramRatio = session->cachedCumDramRatio;
        out->cumulativeAneRatio = session->cachedCumAneRatio;

        session->cachedDelta = *out;
        session->hasCachedDelta = true;

        pthread_mutex_unlock(&session->lock);
        return true;
    }
}
