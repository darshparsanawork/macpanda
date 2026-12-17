// MacPanda — bridge to macOS 27's menu-bar visibility restriction.
//
// macOS 27 removes a status item that grows too wide, so the classic "wide divider" trick no
// longer hides anything. Instead, macOS 27 can restrict the menu bar to an allow-list of apps
// (the mechanism behind assessment/exam mode, in the private MenuBarClientCore framework).
// Hidden Bar (MIT, Dwarves Foundation / Console Labs) found and documented this; this file is
// MacPanda's own small bridge to it. Objective-C so an exception from a changed private API is
// caught and reported instead of crashing the app.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The framework, its two classes and the selectors used resolve on this macOS.
BOOL MPMenuBarVisibilityAvailable(void);

/// Shows only these system items (macOS's own icons, by number) and apps; macOS hides every
/// other app's icon and reflows the bar. `completion` runs on the main queue with the assertion
/// (keep it: hiding lasts until it is invalidated or MacPanda quits) or an error.
void MPMenuBarVisibilityActivate(NSArray<NSNumber *> *systemItems,
                                 NSArray<NSString *> *bundleIdentifiers,
                                 void (^completion)(id _Nullable assertion, NSString * _Nullable error));

/// Lifts a restriction: every icon shows again.
void MPMenuBarVisibilityInvalidate(id assertion);

NS_ASSUME_NONNULL_END
