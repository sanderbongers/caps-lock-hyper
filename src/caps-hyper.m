#import <AppKit/AppKit.h>
#import <IOKit/hid/IOHIDManager.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOKit/hidsystem/IOHIDParameter.h>
#import <IOKit/hidsystem/IOHIDShared.h>
#import <mach/mach_time.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <termios.h>
#include <unistd.h>
#include <errno.h>
#include "HyperMapping.h"
#include "ReportState.h"

static volatile sig_atomic_t stopping;
static bool verify, failed, mapped, exitAfterChord;
static KeyState keys;
static IOHIDServiceClientRef service;
static io_connect_t connection;
static mach_timebase_info_data_t scale;
static uint64_t downAt;
static unsigned taps, chords, letters, fastTaps;
static bool jHeldWithCaps, jChord, raycastSeen, terminalWasFront;
static bool lastLock, waitingForLetter, letterMatches[2];
static CFAbsoluteTime stopAt;
static char typed[3];

static void stop(int unused) { (void)unused; stopping = 1; }

static bool toggle(void) {
    bool before, after;
    IOReturn status = IOHIDGetModifierLockState(connection, kIOHIDCapsLockState, &before);
    if (!status) status = IOHIDSetModifierLockState(connection, kIOHIDCapsLockState, !before);
    if (!status) status = IOHIDGetModifierLockState(connection, kIOHIDCapsLockState, &after);
    if (status || after == before) {
        fprintf(stderr, "Caps Lock did not change (0x%x).\n", status);
        return false;
    }
    lastLock = after;
    return true;
}

static void report(void *ctx, IOReturn status, void *sender, IOHIDReportType type, uint32_t id,
                   uint8_t *bytes, CFIndex length, uint64_t stamp) {
    if (status || type != kIOHIDReportTypeInput || id != 1) return;
    Transition change = decode(&keys, bytes, length);
    if (change == Pressed) {
        mapped = capsMappedForRaycast(service);
        downAt = stamp;
    }
    if (verify && change == Pressed) jHeldWithCaps = false;
    if (verify && mapped && keys.down && change != Invalid && !keys.recovering && letters == 2) {
        const uint8_t *payload = length == 10 ? bytes + 1 : bytes;
        if (memchr(payload + 2, 0x0d, 6)) jHeldWithCaps = true;
    }
    if (!mapped || (change != Solo && change != Chord)) return;
    mapped = false;
    if (!capsMappedForRaycast(service)) return;
    if (change == Chord) {
        if (verify) {
            chords++;
            jChord = jHeldWithCaps;
            puts("CHORD: no lock-state write.");
            if (letters >= 2) { exitAfterChord = true; stopAt = CFAbsoluteTimeGetCurrent() + 2; }
        }
        return;
    }
    if (!toggle()) { failed = true; stopping = 1; return; }
    if (verify) {
        double ms = (stamp - downAt) * (double)scale.numer / scale.denom / 1e6;
        if (ms < 57) fastTaps++;
        taps++;
        waitingForLetter = true;
        printf("TAP %u: %.2f ms; Caps Lock %s.\n", taps, ms, lastLock ? "on" : "off");
    }
}

static void removed(void *ctx, IOReturn result, void *sender) {
    fputs("Keyboard disconnected; restart the helper after reconnecting it.\n", stderr);
    stopping = 1;
}

static IOHIDDeviceRef findKeyboard(IOHIDManagerRef manager) {
    IOHIDManagerSetDeviceMatching(manager, (__bridge CFDictionaryRef)@{
        @kIOHIDDeviceUsagePageKey:@1, @kIOHIDDeviceUsageKey:@6, @"Built-In":@YES});
    NSSet *devices = CFBridgingRelease(IOHIDManagerCopyDevices(manager));
    IOHIDDeviceRef match = NULL;
    for (id object in devices) {
        IOHIDDeviceRef candidate = (__bridge IOHIDDeviceRef)object;
        NSData *desc = (__bridge NSData *)IOHIDDeviceGetProperty(candidate, CFSTR("ReportDescriptor"));
        if (desc.length < sizeof(layout) || memcmp(desc.bytes, layout, sizeof(layout))) continue;
        if (match) return NULL;
        match = candidate;
    }
    return match ? (IOHIDDeviceRef)CFRetain(match) : NULL;
}

static void collectLetters(void) {
    char input[32];
    ssize_t count = read(STDIN_FILENO, input, sizeof(input));
    if (count < 0 && errno != EINTR && errno != EAGAIN) { stopping = 1; failed = true; return; }
    for (ssize_t i = 0; i < count; ++i) {
        if (!waitingForLetter || (input[i] != 'a' && input[i] != 'A') || letters >= 2) continue;
        typed[letters] = input[i];
        letterMatches[letters] = waitingForLetter && (input[i] == 'A') == lastLock;
        waitingForLetter = false;
        printf("TERMINAL received %c\n", input[i]);
        letters++;
    }
}

static int runHelper(IOHIDDeviceRef device) {
    IOHIDDeviceRegisterRemovalCallback(device, removed, NULL);
    NSNumber *maximum = (__bridge NSNumber *)IOHIDDeviceGetProperty(device, CFSTR(kIOHIDMaxInputReportSizeKey));
    NSMutableData *buffer __attribute__((objc_precise_lifetime)) =
        [NSMutableData dataWithLength:MAX(10, maximum.integerValue)];
    IOHIDDeviceRegisterInputReportWithTimeStampCallback(device, buffer.mutableBytes, buffer.length, report, NULL);
    IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    bool initial = false;
    struct termios saved = {0};
    if (verify) {
        if (tcgetattr(STDIN_FILENO, &saved) ||
            IOHIDGetModifierLockState(connection, kIOHIDCapsLockState, &initial)) return 1;
        struct termios raw = saved;
        raw.c_lflag &= ~(ICANON | ECHO);
        raw.c_cc[VMIN] = 0;
        raw.c_cc[VTIME] = 0;
        if (tcsetattr(STDIN_FILENO, TCSANOW, &raw)) return 1;
        puts("READY: waiting for Raycast Hyper on Caps Lock. Keep this terminal open.");
        stopAt = CFAbsoluteTimeGetCurrent() + 300;
    } else puts("Running. Caps Lock is handled only while its Raycast F20 mapping is active. Ctrl-C stops the helper.");
    bool announced = false;
    CFAbsoluteTime nextCheck = 0;
    while (!stopping) {
        @autoreleasepool {
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, verify ? 0.02 : 1, false);
            if (!verify) continue;
            collectLetters();
            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            if (!announced && now >= nextCheck) {
                nextCheck = now + 0.5;
                if (capsMappedForRaycast(service)) {
                    announced = true;
                    puts("ACTIVE. Tap Caps Lock, release, type a. Do that twice, then use the assigned Hyper shortcut.");
                }
            }
            NSString *front = NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier;
            if ([front isEqualToString:@"com.googlecode.iterm2"] || [front isEqualToString:@"com.apple.Terminal"]) terminalWasFront = true;
            if (terminalWasFront && jHeldWithCaps && letters == 2 && [front isEqualToString:@"com.raycast.macos"]) raycastSeen = true;
            if (now >= stopAt) break;
        }
    }
    IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), kCFRunLoopDefaultMode);
    if (verify) {
        tcsetattr(STDIN_FILENO, TCSANOW, &saved);
        if (taps && IOHIDSetModifierLockState(connection, kIOHIDCapsLockState, initial)) failed = true;
        printf("SUMMARY: taps=%u fast=%u text=%s chords=%u hyper-j=%s raycast-front=%s\n",
               taps, fastTaps, typed, chords, jChord ? "yes" : "no", raycastSeen ? "yes" : "no");
        bool passed = !failed && exitAfterChord && taps == 2 && fastTaps > 0 && letters == 2 &&
            letterMatches[0] && letterMatches[1] && typed[0] != typed[1] && chords == 1 && jChord && raycastSeen;
        return passed ? 0 : 1;
    }
    return failed ? 1 : 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        setbuf(stdout, NULL);
        verify = argc == 2 && !strcmp(argv[1], "--verify");
        if (!(verify || argc == 1)) { fputs("Usage: caps-hyper [--verify]\n", stderr); return 2; }
        if (verify && !isatty(STDIN_FILENO)) { fputs("Verification needs a terminal.\n", stderr); return 1; }
        if (!verify && [NSBundle.mainBundle.bundleIdentifier isEqualToString:@"local.caps-lock-hyper"] &&
            IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted) {
            fputs("Waiting for Input Monitoring for Caps Lock Hyper.app.\n", stderr);
            IOHIDRequestAccess(kIOHIDRequestTypeListenEvent);
            while (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted)
                sleep(5);
        }
        if (IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) != kIOHIDAccessTypeGranted) {
            fputs("Input Monitoring unavailable. Run from the terminal that has permission.\n", stderr); return 1;
        }
        NSString *lockPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"local.caps-hyper.lock"];
        int lock = open(lockPath.fileSystemRepresentation, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (lock < 0 || flock(lock, LOCK_EX | LOCK_NB)) {
            fputs("Cannot acquire lock; another helper may be running.\n", stderr); return 1;
        }
        signal(SIGINT, stop); signal(SIGTERM, stop); signal(SIGHUP, stop);
        mach_timebase_info(&scale);
        IOHIDEventSystemClientRef client = IOHIDEventSystemClientCreateSimpleClient(NULL);
        service = client ? builtInKeyboardService(client) : NULL;
        IOHIDManagerRef manager = IOHIDManagerCreate(NULL, 0);
        IOHIDDeviceRef device = manager ? findKeyboard(manager) : NULL;
        io_service_t system = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"));
        if (!service || !device || !system) { fputs("Supported built-in keyboard unavailable.\n", stderr); return 1; }
        IOReturn status = IOServiceOpen(system, mach_task_self(), kIOHIDParamConnectType, &connection);
        IOObjectRelease(system);
        if (status || (status = IOHIDDeviceOpen(device, kIOHIDOptionsTypeNone))) {
            fprintf(stderr, "Keyboard access failed: 0x%x\n", status); return 1;
        }
        int result = runHelper(device);
        IOServiceClose(connection); IOHIDDeviceClose(device, 0);
        CFRelease(device); CFRelease(manager); CFRelease(service); CFRelease(client);
        close(lock);
        return result;
    }
}
