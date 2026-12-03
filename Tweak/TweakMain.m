#import "XianyuPadCommon.h"

static void XPInstallAllHooksOnce(const char *trigger) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        XPLog(@"Installing hooks via %s (post-main)...", trigger ? trigger : "unknown");
        XPInstallStageManagerLayoutHooks();
        XPInstallAdBlockerHooks();
        XPLog(@"All hooks installed.");
    });
}

static IMP orig_UIApplication_setDelegate = NULL;
static void hook_UIApplication_setDelegate(id self, SEL _cmd, id<UIApplicationDelegate> delegate) {
    if (delegate) {
        XPInstallAllHooksOnce("UIApplication.setDelegate");
    }
    ((void (*)(id, SEL, id))orig_UIApplication_setDelegate)(self, _cmd, delegate);
}

__attribute__((constructor))
static void XianyuPadInit(void) {
    @autoreleasepool {
        XPLog(@"Initializing XianyuPad (Scheme A + Flutter 600pt + AdBlock) [deferred mode]...");
        // Defer touching Runner/Swift/UIKit child classes until UIApplicationMain sets
        // the app delegate, after all Runner C++ __mod_init_func and +load methods complete.
        XPHookInstance([UIApplication class],
                       @selector(setDelegate:),
                       (IMP)hook_UIApplication_setDelegate,
                       &orig_UIApplication_setDelegate);
        [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                        object:nil
                                                         queue:nil
                                                    usingBlock:^(NSNotification *note) {
            (void)note;
            XPInstallAllHooksOnce("UIApplicationDidFinishLaunchingNotification");
        }];
    }
}
