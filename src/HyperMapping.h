#import <Foundation/Foundation.h>
#import <IOKit/hidsystem/IOHIDEventSystemClient.h>
#import <IOKit/hidsystem/IOHIDServiceClient.h>

static IOHIDServiceClientRef builtInKeyboardService(IOHIDEventSystemClientRef client) {
    NSArray *services = CFBridgingRelease(IOHIDEventSystemClientCopyServices(client));
    IOHIDServiceClientRef found = NULL;
    for (id object in services) {
        IOHIDServiceClientRef service = (__bridge IOHIDServiceClientRef)object;
        if (!IOHIDServiceClientConformsTo(service, 1, 6)) continue;
        NSNumber *builtIn = CFBridgingRelease(IOHIDServiceClientCopyProperty(service, CFSTR("Built-In")));
        if (!builtIn.boolValue) continue;
        if (found) return NULL;
        found = service;
    }
    return found ? (IOHIDServiceClientRef)CFRetain(found) : NULL;
}

static bool capsMappedForRaycast(IOHIDServiceClientRef service) {
    NSArray *pairs = CFBridgingRelease(IOHIDServiceClientCopyProperty(service, CFSTR("UserKeyMapping")));
    if (![pairs isKindOfClass:NSArray.class]) return false;
    for (NSDictionary *pair in pairs) {
        if (![pair isKindOfClass:NSDictionary.class]) continue;
        if ([pair[@"HIDKeyboardModifierMappingSrc"] unsignedLongLongValue] == 0x700000039ULL &&
            [pair[@"HIDKeyboardModifierMappingDst"] unsignedLongLongValue] == 0x70000006fULL) return true;
    }
    return false;
}
