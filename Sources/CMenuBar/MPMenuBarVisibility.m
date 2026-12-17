#import "MPMenuBarVisibility.h"
#import <dlfcn.h>
#import <objc/message.h>

static NSString *const kFramework = @"/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore";

static Class ConfigurationClass(void) { return NSClassFromString(@"MBAssessmentModeConfiguration"); }
static Class AssertionClass(void) { return NSClassFromString(@"MBAssessmentModeAssertion"); }

BOOL MPMenuBarVisibilityAvailable(void) {
    static BOOL loaded = NO;
    if (!loaded) {
        if (!dlopen(kFramework.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL)) return NO;
        loaded = YES;
    }
    Class c = ConfigurationClass(), a = AssertionClass();
    return c && a
        && [c instancesRespondToSelector:@selector(initWithAllowedSystemItems:allowedBundleIdentifiers:)]
        && [a instancesRespondToSelector:@selector(activateWithConfiguration:completionHandler:)]
        && [a instancesRespondToSelector:@selector(invalidate)];
}

void MPMenuBarVisibilityActivate(NSArray<NSNumber *> *systemItems,
                                 NSArray<NSString *> *bundleIdentifiers,
                                 void (^completion)(id _Nullable assertion, NSString * _Nullable error)) {
    void (^done)(id, NSString *) = ^(id assertion, NSString *error) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(assertion, error); });
    };
    if (!MPMenuBarVisibilityAvailable()) { done(nil, @"Not available on this macOS"); return; }
    @try {
        // The framework indexes into both lists, so they must be arrays.
        id configuration = ((id (*)(id, SEL, NSArray *, NSArray *))objc_msgSend)(
            [ConfigurationClass() alloc], @selector(initWithAllowedSystemItems:allowedBundleIdentifiers:),
            [NSArray arrayWithArray:systemItems], [NSArray arrayWithArray:bundleIdentifiers]);
        id assertion = [[AssertionClass() alloc] init];
        if (!configuration || !assertion) { done(nil, @"Couldn't create the restriction"); return; }
        ((void (*)(id, SEL, id, void (^)(NSError *)))objc_msgSend)(
            assertion, @selector(activateWithConfiguration:completionHandler:), configuration, ^(NSError *error) {
                done(error ? nil : assertion, error ? error.localizedDescription : nil);
            });
    } @catch (NSException *e) {
        done(nil, [NSString stringWithFormat:@"%@: %@", e.name, e.reason]);
    }
}

void MPMenuBarVisibilityInvalidate(id assertion) {
    @try {
        if ([assertion respondsToSelector:@selector(invalidate)]) {
            ((void (*)(id, SEL))objc_msgSend)(assertion, @selector(invalidate));
        }
    } @catch (NSException *e) {
        NSLog(@"MacPanda: lifting the menu bar restriction raised %@", e.reason);
    }
}
