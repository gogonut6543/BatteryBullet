// Bridge to macOS's built-in charge limit, the one behind System Settings > Battery.
//
// The service is PowerUIAgent, reached through the private PowerUI framework, so the
// framework is loaded at runtime and nothing here links against private headers.
// The class, selector and preference names used below were documented publicly by the
// open-source projects batt (charlie0129) and ampere (az-code-lab).

#import <Foundation/Foundation.h>
#import <dlfcn.h>
#include <notify.h>
#include <string.h>
#include <unistd.h>

#include "CSMCKit.h"

/// Shape of PowerUISmartChargeClient, declared so the compiler knows the signatures.
@protocol BBSmartChargeClient <NSObject>
- (instancetype)initWithClientName:(NSString *)name;
- (BOOL)isMCLSupported;
- (unsigned char)getMCLLimitWithError:(NSError **)error;
- (BOOL)setMCLLimit:(unsigned char)limit error:(NSError **)error;
- (unsigned long long)isMCLCurrentlyEnabled:(NSError **)error;
- (NSArray *)availableChargeLimitsWithError:(NSError **)error;
- (BOOL)disableMCL:(NSError **)error;
- (BOOL)enableMCL:(NSError **)error;
@end

static const char *const kPowerUIPath =
    "/System/Library/PrivateFrameworks/PowerUI.framework/Versions/A/PowerUI";
static CFStringRef const kLimiterDomain = CFSTR("com.apple.smartcharging.topoffprotection");
static const char *const kLimiterReloadNotification = "com.apple.smartcharging.defaultschanged";

static void bb_fill_error(char *err, size_t errLen, NSString *message) {
    if (err == NULL || errLen == 0) return;
    const char *text = message.UTF8String;
    strlcpy(err, text != NULL ? text : "unknown error", errLen);
}

static void bb_fill_nserror(char *err, size_t errLen, NSError *error, NSString *fallback) {
    bb_fill_error(err, errLen, error != nil ? error.localizedDescription : fallback);
}

/// The client is created once and reused; nil when the service is missing or has changed shape.
static id<BBSmartChargeClient> bb_limiter_client(void) {
    static id<BBSmartChargeClient> client = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        if (dlopen(kPowerUIPath, RTLD_NOW) == NULL) return;
        Class cls = NSClassFromString(@"PowerUISmartChargeClient");
        if (cls == Nil || ![cls instancesRespondToSelector:@selector(initWithClientName:)]) return;

        id<BBSmartChargeClient> candidate = [(id<BBSmartChargeClient>)[cls alloc] initWithClientName:@"BatteryBullet"];
        if (candidate == nil) return;

        // Refuse to use a service whose methods we do not recognise.
        if (![candidate respondsToSelector:@selector(isMCLSupported)] ||
            ![candidate respondsToSelector:@selector(getMCLLimitWithError:)] ||
            ![candidate respondsToSelector:@selector(setMCLLimit:error:)] ||
            ![candidate respondsToSelector:@selector(isMCLCurrentlyEnabled:)] ||
            ![candidate respondsToSelector:@selector(availableChargeLimitsWithError:)] ||
            ![candidate respondsToSelector:@selector(disableMCL:)]) {
            return;
        }
        client = candidate;
    });
    return client;
}

bool bb_native_limit_supported(void) {
    @autoreleasepool {
        id<BBSmartChargeClient> c = bb_limiter_client();
        return c != nil && [c isMCLSupported];
    }
}

bool bb_native_limit_exact_supported(void) {
    @autoreleasepool {
        // The preference layout has only been checked on macOS 27.
        if (NSProcessInfo.processInfo.operatingSystemVersion.majorVersion != 27) return false;
        if (geteuid() != 0) return false;
        id<BBSmartChargeClient> c = bb_limiter_client();
        return c != nil && [c isMCLSupported] && [c respondsToSelector:@selector(enableMCL:)];
    }
}

int bb_native_limit_available(int *outLimits, int maxCount) {
    @autoreleasepool {
        id<BBSmartChargeClient> c = bb_limiter_client();
        if (c == nil || outLimits == NULL || maxCount <= 0) return -1;
        NSError *error = nil;
        NSArray *limits = [c availableChargeLimitsWithError:&error];
        if (![limits isKindOfClass:NSArray.class]) return -1;
        int count = 0;
        for (id value in limits) {
            if (count >= maxCount) break;
            if ([value respondsToSelector:@selector(intValue)]) outLimits[count++] = [value intValue];
        }
        return count;
    }
}

bool bb_native_limit_get(int *outLimit, bool *outEnabled, char *err, size_t errLen) {
    @autoreleasepool {
        id<BBSmartChargeClient> c = bb_limiter_client();
        if (c == nil) {
            bb_fill_error(err, errLen, @"macOS charge limit service is unavailable");
            return false;
        }
        NSError *error = nil;
        unsigned char limit = [c getMCLLimitWithError:&error];
        if (error != nil) {
            bb_fill_nserror(err, errLen, error, nil);
            return false;
        }
        error = nil;
        unsigned long long enabled = [c isMCLCurrentlyEnabled:&error];
        if (error != nil) {
            bb_fill_nserror(err, errLen, error, nil);
            return false;
        }
        if (outLimit != NULL) *outLimit = (int)limit;
        if (outEnabled != NULL) *outEnabled = enabled != 0;
        return true;
    }
}

bool bb_native_limit_set(int limit, char *err, size_t errLen) {
    @autoreleasepool {
        id<BBSmartChargeClient> c = bb_limiter_client();
        if (c == nil) {
            bb_fill_error(err, errLen, @"macOS charge limit service is unavailable");
            return false;
        }
        if (limit < 1 || limit > 100) {
            bb_fill_error(err, errLen, @"charge limit must be between 1 and 100");
            return false;
        }
        NSError *error = nil;
        BOOL ok = [c setMCLLimit:(unsigned char)limit error:&error];
        if (!ok || error != nil) {
            bb_fill_nserror(err, errLen, error, @"macOS refused the charge limit");
            return false;
        }
        return true;
    }
}

bool bb_native_limit_enable(char *err, size_t errLen) {
    @autoreleasepool {
        id<BBSmartChargeClient> c = bb_limiter_client();
        if (c == nil || ![c respondsToSelector:@selector(enableMCL:)]) {
            bb_fill_error(err, errLen, @"macOS charge limit cannot be switched on from here");
            return false;
        }
        NSError *error = nil;
        BOOL ok = [c enableMCL:&error];
        if (!ok || error != nil) {
            bb_fill_nserror(err, errLen, error, @"macOS refused to switch the charge limit on");
            return false;
        }
        return true;
    }
}

bool bb_native_limit_disable(char *err, size_t errLen) {
    @autoreleasepool {
        id<BBSmartChargeClient> c = bb_limiter_client();
        if (c == nil) {
            bb_fill_error(err, errLen, @"macOS charge limit service is unavailable");
            return false;
        }
        NSError *error = nil;
        BOOL ok = [c disableMCL:&error];
        if (!ok || error != nil) {
            bb_fill_nserror(err, errLen, error, @"macOS refused to switch the charge limit off");
            return false;
        }
        return true;
    }
}

bool bb_native_limit_write_exact(int limit, char *err, size_t errLen) {
    @autoreleasepool {
        if (limit < 1 || limit > 99) {
            bb_fill_error(err, errLen, @"exact charge target must be between 1 and 99");
            return false;
        }
        if (!bb_native_limit_exact_supported()) {
            bb_fill_error(err, errLen, @"exact charge targets need the root daemon on macOS 27");
            return false;
        }
        // Root's own preference domain, which is the one the root PowerUIAgent reads.
        CFPreferencesSetValue(CFSTR("MCLFeatureState"), (__bridge CFNumberRef)@1,
                              kLimiterDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        CFPreferencesSetValue(CFSTR("mclLimitValue"), (__bridge CFNumberRef)@(limit),
                              kLimiterDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
        if (!CFPreferencesSynchronize(kLimiterDomain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)) {
            bb_fill_error(err, errLen, @"could not save the charge target");
            return false;
        }
        if (notify_post(kLimiterReloadNotification) != NOTIFY_STATUS_OK) {
            bb_fill_error(err, errLen, @"could not tell macOS to reload the charge target");
            return false;
        }
        return true;
    }
}
