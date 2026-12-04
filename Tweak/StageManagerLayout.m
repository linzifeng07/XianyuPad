#import "XianyuPadCommon.h"
#import <QuartzCore/QuartzCore.h>

static os_unfair_lock gXPBoundsLock = OS_UNFAIR_LOCK_INIT;
static CGRect gXPCachedWindowBounds = {{0, 0}, {0, 0}};
static BOOL gXPHasCachedBounds = NO;
static CGFloat gXPLastHomeCVWidth = 0.0;

static void XPUpdateLastHomeCVWidth(CGFloat w) {
    if (!isfinite(w) || w < 100.0) return;
    os_unfair_lock_lock(&gXPBoundsLock);
    gXPLastHomeCVWidth = w;
    os_unfair_lock_unlock(&gXPBoundsLock);
}

static CGFloat XPGetLastHomeCVWidth(void) {
    os_unfair_lock_lock(&gXPBoundsLock);
    CGFloat w = gXPLastHomeCVWidth;
    os_unfair_lock_unlock(&gXPBoundsLock);
    return w;
}

void XPUpdateCachedWindowBounds(CGRect bounds) {
    if (bounds.size.width < 100.0 || bounds.size.height < 100.0) return;
    os_unfair_lock_lock(&gXPBoundsLock);
    gXPCachedWindowBounds = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
    gXPHasCachedBounds = YES;
    os_unfair_lock_unlock(&gXPBoundsLock);
}

CGRect XPGetCachedWindowBounds(BOOL *outHasBounds) {
    os_unfair_lock_lock(&gXPBoundsLock);
    BOOL has = gXPHasCachedBounds;
    CGRect rect = gXPCachedWindowBounds;
    os_unfair_lock_unlock(&gXPBoundsLock);
    if (outHasBounds) *outHasBounds = has;
    return rect;
}

// ---------------------------------------------------------------------------
// Thread-local flag to steer FMRootViewController onto modern Foldable/Adaptive
// tab architecture (FMTabBar + FMFoldableTabLayoutCoordinator + FMSplitHost).
// ---------------------------------------------------------------------------
static _Thread_local BOOL gXPForceNotIPad = NO;

static const void *kXPLastCollectionWidthKey = &kXPLastCollectionWidthKey;
static const void *kXPBordersAddedKey = &kXPBordersAddedKey;
static const void *kXPLeftBorderKey = &kXPLeftBorderKey;
static const void *kXPRightBorderKey = &kXPRightBorderKey;

static BOOL gXPLayoutRefreshScheduled = NO;

static BOOL XPHasActiveSplitSecondaryInVC(UIViewController *vc) {
    if (!vc) return NO;
    if ([NSStringFromClass([vc class]) isEqualToString:@"FMSplitHostViewController"]) {
        if ([vc respondsToSelector:@selector(visiblePanes)]) {
            NSArray *panes = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(visiblePanes));
            if (panes.count > 1) return YES;
        }
        if ([vc respondsToSelector:@selector(secondaryNavigationController)]) {
            UINavigationController *sec = ((id (*)(id, SEL))objc_msgSend)(vc, @selector(secondaryNavigationController));
            if (sec && sec.viewControllers.count > 0 && vc.view.bounds.size.width >= 860.0) {
                return YES;
            }
        }
    }
    for (UIViewController *child in vc.childViewControllers) {
        if (XPHasActiveSplitSecondaryInVC(child)) return YES;
    }
    if (vc.presentedViewController && XPHasActiveSplitSecondaryInVC(vc.presentedViewController)) {
        return YES;
    }
    return NO;
}

// ---------------------------------------------------------------------------
// Recursive layout synchronization after Stage Manager resize
// ---------------------------------------------------------------------------
static void XPRefreshViewHierarchy(UIView *view) {
    if (!view) return;
    if ([view isKindOfClass:[UICollectionView class]]) {
        UICollectionView *cv = (UICollectionView *)view;
        UICollectionViewLayout *layout = cv.collectionViewLayout;
        NSString *layoutName = NSStringFromClass([layout class]);
        NSString *cvName = NSStringFromClass([cv class]);
        if ([layoutName containsString:@"Waterfall"] ||
            [layoutName isEqualToString:@"FMHomeTabPageLayout"] ||
            [cvName containsString:@"FMHome"] ||
            [cvName containsString:@"Search"]) {
            [layout invalidateLayout];
            [cv setNeedsLayout];
        }
    }
    for (UIView *sub in view.subviews) {
        XPRefreshViewHierarchy(sub);
    }
}

static const void *kXPLastTraitSizeClassKey = &kXPLastTraitSizeClassKey;
static _Thread_local BOOL gXPInTraitCollection = NO;

static UITraitCollection *XPApplyHorizontalSizeClassToTraits(UIViewController *vc, UITraitCollection *orig) {
    if (!orig || !XPIsPadDevice()) return orig;
    UIView *v = [vc isViewLoaded] ? vc.viewIfLoaded : nil;
    CGFloat refW = (v && v.bounds.size.width >= 100.0) ? v.bounds.size.width : XPActiveWindowSize().width;
    if (refW < 100.0) return orig;
    UIUserInterfaceSizeClass target = XPIsWideSplitWidth(refW)
        ? UIUserInterfaceSizeClassRegular
        : UIUserInterfaceSizeClassCompact;
    if (orig.horizontalSizeClass == target) return orig;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    UITraitCollection *hc = [UITraitCollection traitCollectionWithHorizontalSizeClass:target];
    return [UITraitCollection traitCollectionWithTraitsFromCollections:@[orig, hc]];
#pragma clang diagnostic pop
}

static void XPUpdateHorizontalSizeClassForVC(UIViewController *vc, CGFloat width) {
    if (!vc || width < 100.0 || !XPIsPadDevice()) return;
    UIUserInterfaceSizeClass target = XPIsWideSplitWidth(width)
        ? UIUserInterfaceSizeClassRegular
        : UIUserInterfaceSizeClassCompact;
    if (@available(iOS 17.0, *)) {
        id<UITraitOverrides> overrides = vc.traitOverrides;
        if (!overrides) return;

        // UITraitOverrides raises NSInternalInconsistencyException inside
        // -[_UITraitOverrides _valueForNSIntegerTraitToken:] if horizontalSizeClass
        // getter is called before the trait is present in the overrides table.
        Class hTraitCls = objc_getClass("UITraitHorizontalSizeClass");
        BOOL shouldUpdate = YES;
        if (hTraitCls && [overrides respondsToSelector:@selector(containsTrait:)]) {
            if ([overrides containsTrait:(Class<UITraitDefinition>)hTraitCls]) {
                shouldUpdate = (overrides.horizontalSizeClass != target);
            }
        } else {
            NSNumber *cached = objc_getAssociatedObject(vc, kXPLastTraitSizeClassKey);
            shouldUpdate = (!cached || cached.integerValue != target);
        }

        if (shouldUpdate) {
            overrides.horizontalSizeClass = target;
            objc_setAssociatedObject(vc, kXPLastTraitSizeClassKey, @(target), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    } else {
        // iOS 15–16 fallback (pre-UITraitOverrides)
        NSNumber *cached = objc_getAssociatedObject(vc, kXPLastTraitSizeClassKey);
        BOOL changed = (!cached || cached.integerValue != target);
        objc_setAssociatedObject(vc, kXPLastTraitSizeClassKey, @(target), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (vc.parentViewController) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            UITraitCollection *cur = [vc.parentViewController overrideTraitCollectionForChildViewController:vc];
            if (!cur || cur.horizontalSizeClass != target) {
                UITraitCollection *overrideTC = [UITraitCollection traitCollectionWithHorizontalSizeClass:target];
                [vc.parentViewController setOverrideTraitCollection:overrideTC forChildViewController:vc];
            }
#pragma clang diagnostic pop
        } else if (changed && !gXPInTraitCollection && [vc respondsToSelector:@selector(traitCollectionDidChange:)]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
            [vc traitCollectionDidChange:nil];
#pragma clang diagnostic pop
        }
    }
}

static IMP orig_FMRoot_traitCollection = NULL;
static UITraitCollection *hook_FMRoot_traitCollection(UIViewController *self, SEL _cmd) {
    if (gXPInTraitCollection || !XPIsPadDevice()) {
        return ((UITraitCollection *(*)(id, SEL))orig_FMRoot_traitCollection)(self, _cmd);
    }
    gXPInTraitCollection = YES;
    UITraitCollection *orig = ((UITraitCollection *(*)(id, SEL))orig_FMRoot_traitCollection)(self, _cmd);
    UITraitCollection *res = XPApplyHorizontalSizeClassToTraits(self, orig);
    gXPInTraitCollection = NO;
    return res;
}

static IMP orig_FMSplit_traitCollection = NULL;
static UITraitCollection *hook_FMSplit_traitCollection(UIViewController *self, SEL _cmd) {
    if (gXPInTraitCollection || !XPIsPadDevice()) {
        return ((UITraitCollection *(*)(id, SEL))orig_FMSplit_traitCollection)(self, _cmd);
    }
    gXPInTraitCollection = YES;
    UITraitCollection *orig = ((UITraitCollection *(*)(id, SEL))orig_FMSplit_traitCollection)(self, _cmd);
    UITraitCollection *res = XPApplyHorizontalSizeClassToTraits(self, orig);
    gXPInTraitCollection = NO;
    return res;
}

static BOOL XPShouldRunAdaptiveTabBarLayout(UIViewController *vc) {
    if (!vc) return NO;
    // -[FMRootViewController layoutAdaptiveTabBar] calls -[UITraitCollection verticalBarEdge]
    // (iOS 26+ SDK API), which throws doesNotRecognizeSelector: on iPadOS 18.
    SEL verticalEdgeSel = NSSelectorFromString(@"verticalBarEdge");
    if (![UITraitCollection instancesRespondToSelector:verticalEdgeSel]) {
        return NO;
    }
    SEL usesAdaptiveSel = NSSelectorFromString(@"usesAdaptiveTabLayout");
    if ([vc respondsToSelector:usesAdaptiveSel]) {
        return ((BOOL (*)(id, SEL))objc_msgSend)(vc, usesAdaptiveSel);
    }
    return YES;
}

static void XPUpdateFMRootTabBarLayout(UIViewController *vc) {
    if (!vc) return;
    if (XPShouldRunAdaptiveTabBarLayout(vc)) {
        if ([vc respondsToSelector:@selector(layoutAdaptiveTabBar)]) {
            ((void (*)(id, SEL))objc_msgSend)(vc, @selector(layoutAdaptiveTabBar));
        }
        if ([vc respondsToSelector:@selector(updateAdaptiveSystemTabBarVisibility)]) {
            ((void (*)(id, SEL))objc_msgSend)(vc, @selector(updateAdaptiveSystemTabBarVisibility));
        }
    } else if ([vc isViewLoaded]) {
        [vc.view setNeedsLayout];
    }
}

static void XPRefreshControllerHierarchy(UIViewController *vc) {
    if (!vc) return;
    NSString *clsName = NSStringFromClass([vc class]);
    CGFloat refW = (vc.isViewLoaded && vc.view.bounds.size.width > 100.0)
        ? vc.view.bounds.size.width
        : XPActiveWindowSize().width;
    if ([clsName isEqualToString:@"FMRootViewController"]) {
        XPUpdateHorizontalSizeClassForVC(vc, refW);
        XPUpdateFMRootTabBarLayout(vc);
    } else if ([clsName isEqualToString:@"FMSplitHostViewController"]) {
        XPUpdateHorizontalSizeClassForVC(vc, refW);
        if ([vc respondsToSelector:@selector(updatePaneLayout)]) {
            ((void (*)(id, SEL))objc_msgSend)(vc, @selector(updatePaneLayout));
        }
    } else if ([clsName isEqualToString:@"FMHomeViewController"] ||
               [clsName isEqualToString:@"_TtC12XSearchSwift29MainSearchFeedsViewController"]) {
        [vc.view setNeedsLayout];
    }

    for (UIViewController *child in vc.childViewControllers) {
        XPRefreshControllerHierarchy(child);
    }
    if (vc.presentedViewController) {
        XPRefreshControllerHierarchy(vc.presentedViewController);
    }
}

static void XPSyncWindowMetricsAndScheduleRefresh(UIWindow *window) {
    CGSize winSize = window ? window.bounds.size : XPActiveWindowSize();
    if (winSize.width < 100.0 || winSize.height < 100.0) return;
    XPUpdateCachedWindowBounds(CGRectMake(0, 0, winSize.width, winSize.height));

    if (XPIsPadDevice()) {
        Class tbCfgCls = objc_getClass("TBIPadConfig");
        if (tbCfgCls && [tbCfgCls respondsToSelector:@selector(sharedInstance)]) {
            id cfg = ((id (*)(id, SEL))objc_msgSend)(tbCfgCls, @selector(sharedInstance));
            if (cfg) {
                if ([cfg respondsToSelector:@selector(setIsIPad:)]) {
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(cfg, @selector(setIsIPad:), YES);
                }
                if ([cfg respondsToSelector:@selector(setWindowSize:)]) {
                    ((void (*)(id, SEL, CGSize))objc_msgSend)(cfg, @selector(setWindowSize:), winSize);
                }
                if ([cfg respondsToSelector:@selector(setDeviceSize:)]) {
                    ((void (*)(id, SEL, CGSize))objc_msgSend)(cfg, @selector(setDeviceSize:), winSize);
                }
                if ([cfg respondsToSelector:@selector(setIsPortrait:)]) {
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(cfg, @selector(setIsPortrait:), winSize.height >= winSize.width);
                }
            }
        }
    }

    if (gXPLayoutRefreshScheduled) return;
    gXPLayoutRefreshScheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.03 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        gXPLayoutRefreshScheduled = NO;
        UIWindow *activeWin = XPActiveKeyWindow();
        if (!activeWin) return;
        CGSize curSize = activeWin.bounds.size;
        XPUpdateCachedWindowBounds(CGRectMake(0, 0, curSize.width, curSize.height));

        [NSNotificationCenter.defaultCenter postNotificationName:@"FMFoldPostureDidChangeNotification" object:nil];
        [NSNotificationCenter.defaultCenter postNotificationName:@"kTBIpadWillTransitionToSizeNotification"
                                                          object:nil
                                                        userInfo:@{@"kTBIpadTransitionSizeKey": [NSValue valueWithCGSize:curSize]}];

        XPRefreshControllerHierarchy(activeWin.rootViewController);
        XPRefreshViewHierarchy(activeWin);
    });
}

// ---------------------------------------------------------------------------
// 1. Contextual UIScreen.bounds / applicationFrame override for app binaries
// ---------------------------------------------------------------------------
static BOOL XPIsAppLayoutCaller(void *retAddr) {
    Dl_info info;
    if (dladdr(retAddr, &info) && info.dli_fname) {
        return (strstr(info.dli_fname, "/Runner.app/Runner") != NULL ||
                strstr(info.dli_fname, "/Frameworks/yoga") != NULL ||
                strstr(info.dli_fname, "/Frameworks/kun_bridge") != NULL);
    }
    return NO;
}

static IMP orig_UIScreen_bounds = NULL;
static CGRect hook_UIScreen_bounds(UIScreen *self, SEL _cmd) {
    CGRect origRect = ((CGRect (*)(id, SEL))orig_UIScreen_bounds)(self, _cmd);
    if (!XPIsPadDevice() || self != [UIScreen mainScreen]) return origRect;
    if (XPIsAppLayoutCaller(__builtin_return_address(0))) {
        BOOL found = NO;
        CGRect winBounds = XPActiveWindowBounds(&found);
        if (found && winBounds.size.width > 100.0 && winBounds.size.height > 100.0) {
            return winBounds;
        }
    }
    return origRect;
}

static IMP orig_UIScreen_appFrame = NULL;
static CGRect hook_UIScreen_appFrame(UIScreen *self, SEL _cmd) {
    CGRect origRect = ((CGRect (*)(id, SEL))orig_UIScreen_appFrame)(self, _cmd);
    if (!XPIsPadDevice() || self != [UIScreen mainScreen]) return origRect;
    if (XPIsAppLayoutCaller(__builtin_return_address(0))) {
        BOOL found = NO;
        CGRect winBounds = XPActiveWindowBounds(&found);
        if (found && winBounds.size.width > 100.0 && winBounds.size.height > 100.0) {
            return winBounds;
        }
    }
    return origRect;
}

// ---------------------------------------------------------------------------
// 2. FMSceneDelegate hooks (Stage Manager geometry & orientation)
// ---------------------------------------------------------------------------
static BOOL XPIsPrivacyShowingNow(void);

static IMP orig_FMSceneDelegate_willConnect = NULL;
static void hook_FMSceneDelegate_willConnect(id self, SEL _cmd, id scene, id session, id options) {
    XPLog(@"FMSceneDelegate willConnect begin (scene=%@, privacy=%d)", scene, XPIsPrivacyShowingNow());
    ((void (*)(id, SEL, id, id, id))orig_FMSceneDelegate_willConnect)(self, _cmd, scene, session, options);
    UIWindow *winNow = [self respondsToSelector:@selector(window)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(window)) : nil;
    XPLog(@"FMSceneDelegate willConnect end (win=%@, bounds=%@, rootVC=%@)",
          winNow, winNow ? NSStringFromCGRect(winNow.bounds) : @"(nil)", winNow.rootViewController);
    if (XPIsPadDevice()) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIWindow *win = [self respondsToSelector:@selector(window)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(window)) : XPActiveKeyWindow();
            XPSyncWindowMetricsAndScheduleRefresh(win);
        });
    }
}

static IMP orig_FMSceneDelegate_didUpdateCoord = NULL;
static void hook_FMSceneDelegate_didUpdateCoord(id self, SEL _cmd, id windowScene, id prevSpace, NSInteger prevOrient, id prevTraits) {
    ((void (*)(id, SEL, id, id, NSInteger, id))orig_FMSceneDelegate_didUpdateCoord)(self, _cmd, windowScene, prevSpace, prevOrient, prevTraits);
    if (XPIsPadDevice()) {
        UIWindow *win = [self respondsToSelector:@selector(window)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(window)) : XPActiveKeyWindow();
        XPSyncWindowMetricsAndScheduleRefresh(win);
    }
}

static IMP orig_FMSceneDelegate_didUpdateGeom = NULL;
static void hook_FMSceneDelegate_didUpdateGeom(id self, SEL _cmd, id windowScene, id prevGeom) {
    ((void (*)(id, SEL, id, id))orig_FMSceneDelegate_didUpdateGeom)(self, _cmd, windowScene, prevGeom);
    if (XPIsPadDevice()) {
        UIWindow *win = [self respondsToSelector:@selector(window)] ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(window)) : XPActiveKeyWindow();
        XPSyncWindowMetricsAndScheduleRefresh(win);
    }
}

static IMP orig_FMSceneDelegate_orientations = NULL;
static NSUInteger hook_FMSceneDelegate_orientations(id self, SEL _cmd, id windowScene) {
    if (XPIsPadDevice()) {
        return UIInterfaceOrientationMaskAll;
    }
    return ((NSUInteger (*)(id, SEL, id))orig_FMSceneDelegate_orientations)(self, _cmd, windowScene);
}

// ---------------------------------------------------------------------------
// 3. FMViewUtils & FMiOSVersion & FMRootViewController (Unlock Foldable/Split)
// ---------------------------------------------------------------------------
static volatile BOOL gXPRootVCActive = NO;

static BOOL XPIsPrivacyShowingNow(void) {
    if (!NSThread.isMainThread) return NO;
    Class pmCls = objc_getClass("FMPolicyManager");
    SEL shareSel = NSSelectorFromString(@"shareInstance");
    if (pmCls && [pmCls respondsToSelector:shareSel]) {
        id mgr = ((id (*)(id, SEL))objc_msgSend)(pmCls, shareSel);
        SEL privSel = NSSelectorFromString(@"isPrivacyShow");
        if (mgr && [mgr respondsToSelector:privSel]) {
            if (((BOOL (*)(id, SEL))objc_msgSend)(mgr, privSel)) {
                return YES;
            }
        }
    }
    UIWindow *win = XPActiveKeyWindow();
    Class policyAlertCls = objc_getClass("FMPolicyAlertView");
    if (policyAlertCls && win) {
        for (UIView *sub in win.subviews) {
            if ([sub isKindOfClass:policyAlertCls]) return YES;
        }
        if (win.rootViewController.isViewLoaded) {
            for (UIView *sub in win.rootViewController.view.subviews) {
                if ([sub isKindOfClass:policyAlertCls]) return YES;
            }
        }
    }
    return NO;
}

static IMP orig_FMiOSVersion_isIPad = NULL;
static BOOL hook_FMiOSVersion_isIPad(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_FMiOSVersion_isIPad ? ((BOOL (*)(id, SEL))orig_FMiOSVersion_isIPad)(self, _cmd) : NO;
    }
    if (gXPForceNotIPad) return NO;
    return ((BOOL (*)(id, SEL))orig_FMiOSVersion_isIPad)(self, _cmd);
}

static IMP orig_FMViewUtils_isFoldable = NULL;
static BOOL hook_FMViewUtils_isFoldable(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_FMViewUtils_isFoldable ? ((BOOL (*)(id, SEL))orig_FMViewUtils_isFoldable)(self, _cmd) : NO;
    }
    // Defer foldable UI until policy acceptance finishes and FMRootViewController loads,
    // preventing FMPolicyAlertView from hitting foldable SafeArea constraints pre-scene.
    if (!gXPRootVCActive) return NO;
    if (XPIsPrivacyShowingNow()) return NO;
    return YES;
}

static IMP orig_FMViewUtils_foldPosture = NULL;
static NSInteger hook_FMViewUtils_foldPosture(id self, SEL _cmd, UIView *view) {
    if (!XPIsPadDevice()) {
        return orig_FMViewUtils_foldPosture ? ((NSInteger (*)(id, SEL, id))orig_FMViewUtils_foldPosture)(self, _cmd, view) : 0;
    }
    CGFloat w = XPActiveWindowSize().width;
    if ([view isKindOfClass:[UIView class]]) {
        if (view.window && view.window.bounds.size.width > 100.0) {
            w = view.window.bounds.size.width;
        } else if (view.bounds.size.width > 100.0) {
            w = view.bounds.size.width;
        }
    }
    return XPIsWideSplitWidth(w) ? 2 : 1;
}

static _Thread_local BOOL gXPInRootViewWillLayout = NO;

static IMP orig_FMAppDelegate_didFinish = NULL;
static BOOL hook_FMAppDelegate_didFinish(id self, SEL _cmd, id app, id opts) {
    XPLog(@"FMAppDelegate application:didFinishLaunching begin");
    BOOL ret = ((BOOL (*)(id, SEL, id, id))orig_FMAppDelegate_didFinish)(self, _cmd, app, opts);
    XPLog(@"FMAppDelegate application:didFinishLaunching end -> %d", ret);
    return ret;
}

static IMP orig_FMAppDelegate_safeDidFinish = NULL;
static BOOL hook_FMAppDelegate_safeDidFinish(id self, SEL _cmd, id app, id opts) {
    XPLog(@"FMAppDelegate fmSafeModeApplication:didFinishLaunching begin");
    BOOL ret = ((BOOL (*)(id, SEL, id, id))orig_FMAppDelegate_safeDidFinish)(self, _cmd, app, opts);
    XPLog(@"FMAppDelegate fmSafeModeApplication:didFinishLaunching end -> %d (privacy=%d)", ret, XPIsPrivacyShowingNow());
    return ret;
}

static IMP orig_FMAppDelegate_dealSafe = NULL;
static BOOL hook_FMAppDelegate_dealSafe(id self, SEL _cmd, id app, id opts) {
    XPLog(@"FMAppDelegate dealSafeModelWithAPPlication begin");
    BOOL ret = ((BOOL (*)(id, SEL, id, id))orig_FMAppDelegate_dealSafe)(self, _cmd, app, opts);
    XPLog(@"FMAppDelegate dealSafeModelWithAPPlication end -> %d", ret);
    return ret;
}

static IMP orig_FMRoot_init = NULL;
static id hook_FMRoot_init(id self, SEL _cmd) {
    id obj = ((id (*)(id, SEL))orig_FMRoot_init)(self, _cmd);
    XPLog(@"FMRootViewController init -> %@", obj);
    return obj;
}

static IMP orig_FMRoot_loadView = NULL;
static void hook_FMRoot_loadView(UIViewController *self, SEL _cmd) {
    BOOL privacy = XPIsPrivacyShowingNow();
    XPLog(@"FMRootViewController loadView begin (privacy=%d)", privacy);
    if (!privacy) {
        gXPRootVCActive = YES;
    }
    ((void (*)(id, SEL))orig_FMRoot_loadView)(self, _cmd);
    if (self.isViewLoaded && self.view.window && self.view.bounds.size.width > 100.0) {
        XPUpdateHorizontalSizeClassForVC(self, self.view.bounds.size.width);
    }
    XPLog(@"FMRootViewController loadView end");
}

static IMP orig_FMRoot_viewWillLayout = NULL;
static void hook_FMRoot_viewWillLayout(UIViewController *self, SEL _cmd) {
    if (!XPIsPrivacyShowingNow()) {
        gXPRootVCActive = YES;
    }
    if (!gXPInRootViewWillLayout && self.isViewLoaded && self.view.window && self.view.bounds.size.width > 100.0) {
        gXPInRootViewWillLayout = YES;
        XPUpdateHorizontalSizeClassForVC(self, self.view.bounds.size.width);
        gXPInRootViewWillLayout = NO;
    }
    if (orig_FMRoot_viewWillLayout) {
        ((void (*)(id, SEL))orig_FMRoot_viewWillLayout)(self, _cmd);
    }
}

static IMP orig_FMRoot_viewDidAppear = NULL;
static void hook_FMRoot_viewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
    XPLog(@"FMRootViewController viewDidAppear (animated=%d, bounds=%@)",
          animated, self.isViewLoaded ? NSStringFromCGRect(self.view.bounds) : @"(unloaded)");
    if (orig_FMRoot_viewDidAppear) {
        ((void (*)(id, SEL, BOOL))orig_FMRoot_viewDidAppear)(self, _cmd, animated);
    }
}

static IMP orig_FMRoot_usesAdaptiveTabLayout = NULL;
static BOOL hook_FMRoot_usesAdaptiveTabLayout(UIViewController *self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_FMRoot_usesAdaptiveTabLayout
            ? ((BOOL (*)(id, SEL))orig_FMRoot_usesAdaptiveTabLayout)(self, _cmd)
            : NO;
    }
    SEL verticalEdgeSel = NSSelectorFromString(@"verticalBarEdge");
    if (![UITraitCollection instancesRespondToSelector:verticalEdgeSel]) {
        return NO;
    }
    return orig_FMRoot_usesAdaptiveTabLayout
        ? ((BOOL (*)(id, SEL))orig_FMRoot_usesAdaptiveTabLayout)(self, _cmd)
        : NO;
}

static IMP orig_FMRoot_loadTabs = NULL;
static void hook_FMRoot_loadTabs(id self, SEL _cmd) {
    BOOL privacy = XPIsPrivacyShowingNow();
    XPLog(@"FMRootViewController loadTabBarViewControllers begin (privacy=%d)", privacy);
    if (!privacy) {
        gXPRootVCActive = YES;
    }
    if (XPIsPadDevice()) {
        gXPForceNotIPad = YES;
        ((void (*)(id, SEL))orig_FMRoot_loadTabs)(self, _cmd);
        gXPForceNotIPad = NO;
    } else {
        ((void (*)(id, SEL))orig_FMRoot_loadTabs)(self, _cmd);
    }
    XPLog(@"FMRootViewController loadTabBarViewControllers end");
}

static IMP orig_FMRoot_willTransition = NULL;
static void hook_FMRoot_willTransition(UIViewController *self, SEL _cmd, CGSize size, id<UIViewControllerTransitionCoordinator> coordinator) {
    if (!XPIsPadDevice()) {
        ((void (*)(id, SEL, CGSize, id))orig_FMRoot_willTransition)(self, _cmd, size, coordinator);
        return;
    }
    XPUpdateCachedWindowBounds(CGRectMake(0, 0, size.width, size.height));
    XPUpdateHorizontalSizeClassForVC(self, size.width);
    ((void (*)(id, SEL, CGSize, id))orig_FMRoot_willTransition)(self, _cmd, size, coordinator);
    [coordinator animateAlongsideTransition:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        XPUpdateHorizontalSizeClassForVC(self, size.width);
        XPUpdateFMRootTabBarLayout(self);
    } completion:^(id<UIViewControllerTransitionCoordinatorContext> ctx) {
        (void)ctx;
        XPSyncWindowMetricsAndScheduleRefresh(self.view.window);
    }];
}

// ---------------------------------------------------------------------------
// 4. FMSplitHostViewController, FMSplitEnvironment, FMSplitRouter & Draggable Divider
//    (Scheme A: >= 860pt dual-pane with iPadOS-style draggable handle, < 860pt single)
// ---------------------------------------------------------------------------
static double gXPCustomSplitFraction = 0.0; // 0.0 = default (~28% left list, ~72% right chat)
static NSString *const kXPSplitPrimaryFractionKey = @"XianyuPad.SplitPrimaryFraction";
static const void *kXPSplitDividerKey = &kXPSplitDividerKey;

static CGFloat XPPrimaryPaneWidthForTotalWidth(CGFloat totalWidth) {
    if (totalWidth <= 0.0) return 300.0;
    CGFloat minPrimary = 240.0;
    CGFloat minSecondary = 360.0;
    CGFloat maxPrimary = MAX(minPrimary, totalWidth - minSecondary);
    CGFloat pw = 0.0;
    if (gXPCustomSplitFraction >= 0.18 && gXPCustomSplitFraction <= 0.88) {
        pw = floor(totalWidth * gXPCustomSplitFraction);
    } else {
        // Default: conversation list occupies the smaller left portion (~28%, 280-360pt),
        // leaving ~72% (at least 540pt) for chat detail on the right.
        pw = floor(totalWidth * 0.28);
        if (pw < 280.0) pw = 280.0;
        if (pw > 360.0) pw = 360.0;
        if (totalWidth - pw < 540.0) {
            pw = MAX(260.0, totalWidth - 540.0);
        }
    }
    if (pw < minPrimary) pw = minPrimary;
    if (pw > maxPrimary) pw = maxPrimary;
    return pw;
}

static void XPNotifyFlutterFocusBeforeClose(UIViewController *host);
static void XPUpdateFlutterFocusAfterResize(UIViewController *host);

@interface XPSplitDividerView : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIViewController *hostVC;
@property (nonatomic, strong) UIView *hairlineView;
@property (nonatomic, strong) UIView *pillContainer;
@property (nonatomic, strong) UIView *pillGrabber;
@property (nonatomic, assign) CGFloat dragStartPrimaryWidth;
@property (nonatomic, assign) CGFloat lastDraggedPrimaryWidth;
@property (nonatomic, assign) BOOL isDragging;
@property (nonatomic, assign) BOOL inDismissZone;
@end

@implementation XPSplitDividerView

- (instancetype)initWithHostVC:(UIViewController *)hostVC {
    self = [super initWithFrame:CGRectMake(0, 0, 32.0, 200.0)];
    if (self) {
        _hostVC = hostVC;
        self.backgroundColor = [UIColor clearColor];
        self.userInteractionEnabled = YES;
        self.exclusiveTouch = YES;

        _hairlineView = [[UIView alloc] init];
        _hairlineView.backgroundColor = [UIColor separatorColor];
        _hairlineView.userInteractionEnabled = NO;
        [self addSubview:_hairlineView];

        // Mimic iPadOS Split View vertical capsule divider grabber
        _pillContainer = [[UIView alloc] init];
        _pillContainer.layer.cornerRadius = 8.0;
        _pillContainer.layer.borderWidth = 0.5;
        _pillContainer.layer.shadowColor = [UIColor blackColor].CGColor;
        _pillContainer.layer.shadowOpacity = 0.16f;
        _pillContainer.layer.shadowOffset = CGSizeMake(0.0, 1.0);
        _pillContainer.layer.shadowRadius = 4.5;
        _pillContainer.userInteractionEnabled = NO;
        [self addSubview:_pillContainer];

        _pillGrabber = [[UIView alloc] init];
        _pillGrabber.layer.cornerRadius = 2.0;
        _pillGrabber.userInteractionEnabled = NO;
        [_pillContainer addSubview:_pillGrabber];

        [self updateThemeColors];

        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
        pan.maximumNumberOfTouches = 1;
        pan.cancelsTouchesInView = YES;
        pan.delegate = self;
        [self addGestureRecognizer:pan];

        UITapGestureRecognizer *doubleTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleDoubleTap:)];
        doubleTap.numberOfTapsRequired = 2;
        [self addGestureRecognizer:doubleTap];
    }
    return self;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if ([gestureRecognizer isKindOfClass:[UIPanGestureRecognizer class]]) {
        CGPoint v = [(UIPanGestureRecognizer *)gestureRecognizer velocityInView:self.superview];
        return fabs(v.x) >= fabs(v.y) * 0.4;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer; (void)otherGestureRecognizer;
    return NO;
}

- (void)updateThemeColors {
    BOOL dark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    if (self.isDragging) {
        self.hairlineView.backgroundColor = dark
            ? [UIColor colorWithRed:1.0 green:0.88 blue:0.20 alpha:0.85]
            : [UIColor colorWithRed:0.95 green:0.75 blue:0.05 alpha:0.90];
        self.pillContainer.backgroundColor = dark
            ? [UIColor colorWithWhite:0.24 alpha:0.96]
            : [UIColor colorWithWhite:1.0 alpha:0.98];
        self.pillContainer.layer.borderColor = dark
            ? [UIColor colorWithRed:1.0 green:0.88 blue:0.20 alpha:0.65].CGColor
            : [UIColor colorWithRed:0.90 green:0.70 blue:0.05 alpha:0.55].CGColor;
        self.pillGrabber.backgroundColor = dark
            ? [UIColor colorWithRed:1.0 green:0.90 blue:0.25 alpha:1.0]
            : [UIColor colorWithWhite:0.15 alpha:0.92];
    } else {
        self.hairlineView.backgroundColor = [UIColor separatorColor];
        self.pillContainer.backgroundColor = dark
            ? [UIColor colorWithWhite:0.18 alpha:0.88]
            : [UIColor colorWithWhite:1.0 alpha:0.92];
        self.pillContainer.layer.borderColor = dark
            ? [UIColor colorWithWhite:1.0 alpha:0.16].CGColor
            : [UIColor colorWithWhite:0.0 alpha:0.10].CGColor;
        self.pillGrabber.backgroundColor = dark
            ? [UIColor colorWithWhite:0.72 alpha:0.90]
            : [UIColor colorWithWhite:0.55 alpha:0.85];
    }
}

- (void)traitCollectionDidChange:(UITraitCollection *)previousTraitCollection {
    [super traitCollectionDidChange:previousTraitCollection];
    [self updateThemeColors];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    CGFloat px = 1.0 / MAX(1.0, self.window ? self.window.screen.scale : 2.0);
    CGFloat lineW = self.isDragging ? 2.0 : MAX(px, 1.0);
    self.hairlineView.frame = CGRectMake((w - lineW) * 0.5, 0.0, lineW, h);
    CGFloat pillW = 16.0;
    CGFloat pillH = 54.0;
    self.pillContainer.frame = CGRectMake((w - pillW) * 0.5, floor((h - pillH) * 0.5), pillW, pillH);
    self.pillGrabber.frame = CGRectMake((pillW - 4.0) * 0.5, (pillH - 28.0) * 0.5, 4.0, 28.0);
}

- (void)applySplitPrimaryWidth:(CGFloat)pw animated:(BOOL)animated {
    UIViewController *host = self.hostVC;
    if (!host || !host.isViewLoaded) return;
    CGRect bounds = host.view.bounds;
    if (bounds.size.width < 860.0) return;

    void (^applyFrames)(void) = ^{
        if ([NSStringFromClass([host class]) isEqualToString:@"FMSplitHostViewController"]) {
            UINavigationController *priNav = [host respondsToSelector:@selector(primaryNavigationController)]
                ? ((id (*)(id, SEL))objc_msgSend)(host, @selector(primaryNavigationController))
                : nil;
            UINavigationController *secNav = [host respondsToSelector:@selector(secondaryNavigationController)]
                ? ((id (*)(id, SEL))objc_msgSend)(host, @selector(secondaryNavigationController))
                : nil;
            UIView *sep = [host respondsToSelector:@selector(separatorView)]
                ? ((id (*)(id, SEL))objc_msgSend)(host, @selector(separatorView))
                : nil;
            if (priNav && priNav.isViewLoaded) {
                priNav.view.frame = CGRectMake(0.0, 0.0, pw, bounds.size.height);
                [priNav.view setNeedsLayout];
                [priNav.topViewController.viewIfLoaded setNeedsLayout];
            }
            if (secNav && secNav.isViewLoaded) {
                CGFloat secY = secNav.view.frame.origin.y;
                CGFloat secH = bounds.size.height - secY;
                if (secY < 0.0 || secY > 120.0 || secH < 100.0) { secY = 0.0; secH = bounds.size.height; }
                secNav.view.frame = CGRectMake(pw, secY, bounds.size.width - pw, secH);
                [secNav.view setNeedsLayout];
                [secNav.topViewController.viewIfLoaded setNeedsLayout];
            }
            if (sep) {
                sep.frame = CGRectMake(pw - 0.5, 0.0, 1.0, bounds.size.height);
            }
            self.frame = CGRectMake(pw - 16.0, 0.0, 32.0, bounds.size.height);
        } else {
            // ParallelViewController fallback
            SEL reloadSel = NSSelectorFromString(@"reloadWithAutoAdjustRightViewController:");
            if ([host respondsToSelector:reloadSel]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(host, reloadSel, NO);
            }
            self.frame = CGRectMake(pw - 16.0, 0.0, 32.0, bounds.size.height);
        }
    };

    if (animated) {
        [UIView animateWithDuration:0.28 delay:0.0 usingSpringWithDamping:0.84 initialSpringVelocity:0.3 options:UIViewAnimationOptionCurveEaseOut animations:^{
            applyFrames();
            [host.view layoutIfNeeded];
        } completion:nil];
    } else {
        applyFrames();
    }
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    UIViewController *host = self.hostVC;
    if (!host || !host.isViewLoaded) return;
    CGFloat totalW = host.view.bounds.size.width;
    if (totalW < 860.0) return;

    CGFloat minPW = 240.0;
    CGFloat minSecW = 360.0;
    CGFloat maxSplitPW = MAX(minPW, totalW - minSecW);
    CGFloat dismissThreshold = totalW - 140.0;

    UINavigationController *secNav = [host respondsToSelector:@selector(secondaryNavigationController)]
        ? ((id (*)(id, SEL))objc_msgSend)(host, @selector(secondaryNavigationController))
        : nil;

    if (pan.state == UIGestureRecognizerStateBegan) {
        self.dragStartPrimaryWidth = XPPrimaryPaneWidthForTotalWidth(totalW);
        self.lastDraggedPrimaryWidth = self.dragStartPrimaryWidth;
        self.isDragging = YES;
        self.inDismissZone = NO;
        [self updateThemeColors];
        [self setNeedsLayout];
        UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [haptic impactOccurred];
        [UIView animateWithDuration:0.14 animations:^{
            self.pillContainer.transform = CGAffineTransformMakeScale(1.16, 1.08);
        }];
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        CGPoint t = [pan translationInView:host.view];
        CGFloat rawPW = floor(self.dragStartPrimaryWidth + t.x);
        if (rawPW < minPW) rawPW = minPW;
        if (rawPW > totalW - 24.0) rawPW = totalW - 24.0;
        self.lastDraggedPrimaryWidth = rawPW;

        BOOL willDismiss = (rawPW >= dismissThreshold);
        if (willDismiss != self.inDismissZone) {
            self.inDismissZone = willDismiss;
            UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            [haptic impactOccurred];
            if (secNav && secNav.isViewLoaded) {
                [UIView animateWithDuration:0.15 animations:^{
                    secNav.view.alpha = willDismiss ? 0.35 : 1.0;
                }];
            }
        }
        [self applySplitPrimaryWidth:rawPW animated:NO];
        // Keep preferredPrimaryWidthFraction in sync during live drag so layout never jumps back
        CGFloat clampedPW = rawPW;
        if (clampedPW < minPW) clampedPW = minPW;
        if (clampedPW > maxSplitPW) clampedPW = maxSplitPW;
        gXPCustomSplitFraction = (double)clampedPW / (double)totalW;
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        self.isDragging = NO;
        BOOL shouldDismiss = (pan.state == UIGestureRecognizerStateEnded && self.lastDraggedPrimaryWidth >= dismissThreshold);
        self.inDismissZone = NO;
        if (secNav && secNav.isViewLoaded) {
            secNav.view.alpha = 1.0;
        }
        [self updateThemeColors];
        [self setNeedsLayout];
        [UIView animateWithDuration:0.16 animations:^{
            self.pillContainer.transform = CGAffineTransformIdentity;
        }];

        if (shouldDismiss) {
            // Dragged all the way to the far right -> close secondary pane & return to standalone primary view
            UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
            [haptic impactOccurred];
            XPNotifyFlutterFocusBeforeClose(host);
            SEL closeSel = NSSelectorFromString(@"closeSecondaryAnimated:");
            if ([host respondsToSelector:closeSel]) {
                ((void (*)(id, SEL, BOOL))objc_msgSend)(host, closeSel, YES);
            }
            return;
        }

        CGFloat targetPW = self.lastDraggedPrimaryWidth;
        BOOL animatedBounce = NO;
        if (targetPW > maxSplitPW) {
            // Released before far-right dismiss zone -> bounce cleanly to exact minimum secondary chat width
            targetPW = maxSplitPW;
            animatedBounce = YES;
            gXPCustomSplitFraction = (double)targetPW / (double)totalW;
        } else {
            // Seamless arbitrary positioning: no magnetic snapping, stop at exact finger position
            if (targetPW < minPW) targetPW = minPW;
            gXPCustomSplitFraction = (double)targetPW / (double)totalW;
        }
        [[NSUserDefaults standardUserDefaults] setDouble:gXPCustomSplitFraction forKey:kXPSplitPrimaryFractionKey];
        if (animatedBounce) {
            UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
            [haptic impactOccurred];
        }
        [self applySplitPrimaryWidth:targetPW animated:animatedBounce];
        XPUpdateFlutterFocusAfterResize(host);
    }
}

- (void)handleDoubleTap:(UITapGestureRecognizer *)tap {
    (void)tap;
    UIViewController *host = self.hostVC;
    if (!host || !host.isViewLoaded) return;
    CGFloat totalW = host.view.bounds.size.width;
    if (totalW < 860.0) return;
    gXPCustomSplitFraction = 0.0;
    [[NSUserDefaults standardUserDefaults] setDouble:0.0 forKey:kXPSplitPrimaryFractionKey];
    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];
    CGFloat pw = XPPrimaryPaneWidthForTotalWidth(totalW);
    [self applySplitPrimaryWidth:pw animated:YES];
    SEL performSel = NSSelectorFromString(@"performPaneLayout");
    if ([host respondsToSelector:performSel]) {
        ((void (*)(id, SEL))objc_msgSend)(host, performSel);
    }
}

@end

static void XPUpdateSplitDividerInHost(UIViewController *host, BOOL showDualPane, CGFloat splitX) {
    if (!XPIsPadDevice() || !host || !host.isViewLoaded) return;
    XPSplitDividerView *divider = objc_getAssociatedObject(host, kXPSplitDividerKey);
    if (!showDualPane) {
        if (divider && !divider.hidden) divider.hidden = YES;
        return;
    }
    if (!divider) {
        divider = [[XPSplitDividerView alloc] initWithHostVC:host];
        [host.view addSubview:divider];
        objc_setAssociatedObject(host, kXPSplitDividerKey, divider, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (divider.superview != host.view) {
        [host.view addSubview:divider];
    }
    divider.hidden = NO;
    CGRect targetFrame = CGRectMake(splitX - 16.0, 0.0, 32.0, host.view.bounds.size.height);
    if (!CGRectEqualToRect(divider.frame, targetFrame)) {
        divider.frame = targetFrame;
    }
    if (host.view.subviews.lastObject != divider) {
        [host.view bringSubviewToFront:divider];
    }
}

static IMP orig_FMSplitEnv_allowsSplit = NULL;
static BOOL hook_FMSplitEnv_allowsSplit(id self, SEL _cmd, UIView *view) {
    if (!XPIsPadDevice()) {
        return orig_FMSplitEnv_allowsSplit
            ? ((BOOL (*)(id, SEL, id))orig_FMSplitEnv_allowsSplit)(self, _cmd, view)
            : NO;
    }
    if (!view || !view.window) return NO;
    return view.bounds.size.width >= 860.0;
}

static IMP orig_FMSplitEnv_resolveFrames = NULL;
static BOOL hook_FMSplitEnv_resolveFrames(id self, SEL _cmd, UIView *view, double fraction, double minPrimary, double minSecondary, CGRect *primaryFrame, CGRect *secondaryFrame) {
    if (!XPIsPadDevice()) {
        return orig_FMSplitEnv_resolveFrames
            ? ((BOOL (*)(id, SEL, id, double, double, double, CGRect *, CGRect *))orig_FMSplitEnv_resolveFrames)(self, _cmd, view, fraction, minPrimary, minSecondary, primaryFrame, secondaryFrame)
            : NO;
    }
    if (!view || !view.window) return NO;
    CGRect b = view.bounds;
    if (b.size.width < 860.0 || b.size.height < 200.0) {
        if (primaryFrame) *primaryFrame = b;
        if (secondaryFrame) *secondaryFrame = CGRectZero;
        return NO;
    }
    CGFloat pw = XPPrimaryPaneWidthForTotalWidth(b.size.width);
    if (primaryFrame) *primaryFrame = CGRectMake(b.origin.x, b.origin.y, pw, b.size.height);
    if (secondaryFrame) *secondaryFrame = CGRectMake(b.origin.x + pw, b.origin.y, b.size.width - pw, b.size.height);
    return YES;
}

static BOOL XPIsMessageDetailTargetURL(NSURL *url) {
    if (!url) return NO;
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"fleamarket"]) return NO;
    NSString *host = url.host.lowercaseString;
    if (host.length == 0) return NO;
    static NSSet<NSString *> *sChatHosts = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sChatHosts = [NSSet setWithArray:@[
            @"x_chat",
            @"chat_message",
            @"message_chat",
            @"custom_chat",
            @"biz_custom_chat",
            @"notice_message_page",
            @"notice_message_page2",
            @"serve_sessions_page",
            @"serve_sessions_page2",
            @"message_session_group",
            @"message_secondary_page",
            @"message_system",
            @"message_comment",
            @"important_message_list_page",
            @"group_chat_selection",
            @"msg_action"
        ]];
    });
    if ([sChatHosts containsObject:host]) return YES;
    if ([host containsString:@"chat"] && ![host containsString:@"setting"] && ![host containsString:@"debug"]) {
        return YES;
    }
    return NO;
}

static void XPSyncSplitDividerForHost(UIViewController *self);

// ---------------------------------------------------------------------------
// 4a. Scheme A: Single-FlutterEngine Snapshot + Instant Focus Switcher
//     Enables Messages Tab (Flutter) + Chat Detail (Flutter) dual-pane without
//     horizontal squishing, blank panes, or touch cross-talk.
// ---------------------------------------------------------------------------
static const void *kXPSplitFocusCoordKey = &kXPSplitFocusCoordKey;

static UIViewController *XPFindActiveFlutterVC(UIViewController *vc, int depth) {
    if (!vc || depth > 4) return nil;
    NSString *cls = NSStringFromClass([vc class]);
    if ([cls containsString:@"XDetail"] || [cls containsString:@"Detail"]) {
        return nil;
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        return XPFindActiveFlutterVC(((UITabBarController *)vc).selectedViewController, depth + 1);
    }
    if ([vc isKindOfClass:[UINavigationController class]]) {
        return XPFindActiveFlutterVC(((UINavigationController *)vc).topViewController, depth + 1);
    }
    Class flutterCls = objc_getClass("FlutterViewController");
    if ((flutterCls && [vc isKindOfClass:flutterCls]) ||
        [cls containsString:@"FBFlutter"] ||
        [cls containsString:@"XFlutterViewController"]) {
        return vc;
    }
    return nil;
}

static UIImage *XPCaptureCrispPaneSnapshot(UIView *view) {
    if (!view || view.bounds.size.width < 10.0 || view.bounds.size.height < 10.0) return nil;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
    fmt.opaque = YES;
    fmt.scale = view.window ? view.window.screen.scale : [UIScreen mainScreen].scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:view.bounds.size format:fmt];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        [[UIColor systemBackgroundColor] setFill];
        UIRectFill(view.bounds);
        [view drawViewHierarchyInRect:view.bounds afterScreenUpdates:NO];
    }];
}

static void XPDetachFlutterContainer(UIViewController *vc) {
    if (!vc) return;
    [vc viewWillDisappear:NO];
    [vc viewDidDisappear:NO];
    SEL detachSel = NSSelectorFromString(@"detachFlutterEngineIfNeeded");
    if ([vc respondsToSelector:detachSel]) {
        ((void (*)(id, SEL))objc_msgSend)(vc, detachSel);
    }
}

static void XPAttachFlutterContainer(UIViewController *vc) {
    if (!vc) return;
    [vc viewWillAppear:NO];
    [vc viewDidAppear:NO];
    SEL attachSel = NSSelectorFromString(@"attatchFlutterEngine");
    if ([vc respondsToSelector:attachSel]) {
        ((void (*)(id, SEL))objc_msgSend)(vc, attachSel);
    }
    SEL metricsSel = NSSelectorFromString(@"updateViewportMetrics");
    if ([vc respondsToSelector:metricsSel]) {
        ((void (*)(id, SEL))objc_msgSend)(vc, metricsSel);
    }
    SEL surfSel = NSSelectorFromString(@"surfaceUpdated:");
    if ([vc respondsToSelector:surfSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(vc, surfSel, YES);
    }
}

@interface XPSplitSnapshotCoverView : UIView
@property (nonatomic, assign) NSInteger side; // 0 = left/primary, 1 = right/secondary
@property (nonatomic, strong) UIImageView *snapshotView;
@property (nonatomic, copy) void (^onActivate)(NSInteger side);
@end

@implementation XPSplitSnapshotCoverView

- (instancetype)initWithSide:(NSInteger)side {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _side = side;
        self.backgroundColor = [UIColor systemBackgroundColor];
        self.clipsToBounds = YES;
        self.userInteractionEnabled = YES;

        _snapshotView = [[UIImageView alloc] initWithFrame:CGRectZero];
        // TopLeft + clipsToBounds guarantees 1:1 crisp pixels and NEVER horizontally squishes!
        _snapshotView.contentMode = UIViewContentModeTopLeft;
        _snapshotView.clipsToBounds = YES;
        _snapshotView.userInteractionEnabled = NO;
        [self addSubview:_snapshotView];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    self.snapshotView.frame = self.bounds;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    (void)touches; (void)event;
    if (self.onActivate) {
        self.onActivate(self.side);
    }
}

@end

@interface XPSplitFlutterFocusCoordinator : NSObject
@property (nonatomic, weak) UIViewController *hostVC;
@property (nonatomic, strong) XPSplitSnapshotCoverView *leftCover;
@property (nonatomic, strong) XPSplitSnapshotCoverView *rightCover;
@property (nonatomic, assign) NSInteger activeSide; // 0 = left, 1 = right
@property (nonatomic, assign) BOOL switching;
@property (nonatomic, assign) NSUInteger switchGen;
@end

@implementation XPSplitFlutterFocusCoordinator

- (instancetype)initWithHostVC:(UIViewController *)hostVC {
    self = [super init];
    if (self) {
        _hostVC = hostVC;
        _activeSide = 1; // right chat active by default when entering dual-pane
        __weak typeof(self) weakSelf = self;
        _leftCover = [[XPSplitSnapshotCoverView alloc] initWithSide:0];
        _leftCover.hidden = YES;
        _leftCover.onActivate = ^(NSInteger side) {
            [weakSelf activateSide:side];
        };
        _rightCover = [[XPSplitSnapshotCoverView alloc] initWithSide:1];
        _rightCover.hidden = YES;
        _rightCover.onActivate = ^(NSInteger side) {
            [weakSelf activateSide:side];
        };
    }
    return self;
}

- (UINavigationController *)primaryNav {
    UIViewController *h = self.hostVC;
    return (h && [h respondsToSelector:@selector(primaryNavigationController)])
        ? ((id (*)(id, SEL))objc_msgSend)(h, @selector(primaryNavigationController))
        : nil;
}

- (UINavigationController *)secondaryNav {
    UIViewController *h = self.hostVC;
    return (h && [h respondsToSelector:@selector(secondaryNavigationController)])
        ? ((id (*)(id, SEL))objc_msgSend)(h, @selector(secondaryNavigationController))
        : nil;
}

- (BOOL)isDualFlutterActive {
    UINavigationController *pri = [self primaryNav];
    UINavigationController *sec = [self secondaryNav];
    if (!pri || !sec || !sec.isViewLoaded || sec.view.hidden || sec.viewControllers.count == 0) return NO;
    return (XPFindActiveFlutterVC(pri, 0) != nil && XPFindActiveFlutterVC(sec, 0) != nil);
}

- (void)captureLeftSnapshotNow {
    UINavigationController *pri = [self primaryNav];
    if (pri && pri.isViewLoaded) {
        UIImage *img = XPCaptureCrispPaneSnapshot(pri.view);
        if (img) {
            self.leftCover.snapshotView.image = img;
        }
    }
}

- (void)activateSide:(NSInteger)targetSide {
    if (self.switching || ![self isDualFlutterActive]) return;
    UINavigationController *pri = [self primaryNav];
    UINavigationController *sec = [self secondaryNav];
    UIViewController *leftFlutter = XPFindActiveFlutterVC(pri, 0);
    UIViewController *rightFlutter = XPFindActiveFlutterVC(sec, 0);
    if (!leftFlutter || !rightFlutter) return;

    if (self.activeSide == targetSide) {
        [self syncCoversForDualPane:YES];
        return;
    }

    self.switching = YES;
    UIViewController *oldFlutter = (self.activeSide == 0) ? leftFlutter : rightFlutter;
    UIViewController *newFlutter = (targetSide == 0) ? leftFlutter : rightFlutter;
    UIView *oldPaneView = (self.activeSide == 0) ? pri.view : sec.view;
    XPSplitSnapshotCoverView *oldCover = (self.activeSide == 0) ? self.leftCover : self.rightCover;
    XPSplitSnapshotCoverView *newCover = (targetSide == 0) ? self.leftCover : self.rightCover;

    // 1. Freeze the outgoing active pane into a 1:1 crisp snapshot before detaching FlutterEngine
    UIImage *snap = XPCaptureCrispPaneSnapshot(oldPaneView);
    if (snap) {
        oldCover.snapshotView.image = snap;
    }
    if (oldCover.superview != oldPaneView) [oldPaneView addSubview:oldCover];
    oldCover.frame = oldPaneView.bounds;
    oldCover.hidden = NO;
    oldCover.alpha = 1.0;
    [oldPaneView bringSubviewToFront:oldCover];

    // 2. Hand FlutterEngine cleanly from old container to newly touched container
    UIView *newPaneView = (targetSide == 0) ? pri.view : sec.view;
    XPDetachFlutterContainer(oldFlutter);
    XPAttachFlutterContainer(newFlutter);
    if (newPaneView) {
        [newPaneView setNeedsLayout];
        [newPaneView layoutIfNeeded];
    }
    SEL metricsSel = NSSelectorFromString(@"updateViewportMetrics");
    if ([newFlutter respondsToSelector:metricsSel]) {
        ((void (*)(id, SEL))objc_msgSend)(newFlutter, metricsSel);
    }
    SEL surfSel = NSSelectorFromString(@"surfaceUpdated:");
    if ([newFlutter respondsToSelector:surfSel]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(newFlutter, surfSel, YES);
    }
    self.activeSide = targetSide;
    self.switchGen++;
    NSUInteger myGen = self.switchGen;

    // 3. Give Flutter ~180ms to rasterize a fresh frame before fading out the snapshot cover
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.18 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.switchGen != myGen) return;
        [UIView animateWithDuration:0.10 animations:^{
            newCover.alpha = 0.0;
        } completion:^(BOOL finished) {
            (void)finished;
            if (strongSelf.switchGen != myGen) {
                newCover.alpha = 1.0;
                return;
            }
            newCover.hidden = YES;
            newCover.alpha = 1.0;
            strongSelf.switching = NO;
        }];
    });
}

- (void)syncCoversForDualPane:(BOOL)dual {
    UINavigationController *pri = [self primaryNav];
    UINavigationController *sec = [self secondaryNav];
    if (!dual || ![self isDualFlutterActive]) {
        self.leftCover.hidden = YES;
        self.rightCover.hidden = YES;
        return;
    }
    if (pri && pri.isViewLoaded) {
        if (self.leftCover.superview != pri.view) [pri.view addSubview:self.leftCover];
        self.leftCover.frame = pri.view.bounds;
        self.leftCover.hidden = (self.activeSide == 0);
        if (!self.leftCover.hidden) [pri.view bringSubviewToFront:self.leftCover];
    }
    if (sec && sec.isViewLoaded) {
        if (self.rightCover.superview != sec.view) [sec.view addSubview:self.rightCover];
        self.rightCover.frame = sec.view.bounds;
        self.rightCover.hidden = (self.activeSide == 1);
        if (!self.rightCover.hidden) [sec.view bringSubviewToFront:self.rightCover];
    }
}

- (void)prepareForClosingSecondary {
    self.leftCover.hidden = YES;
    self.rightCover.hidden = YES;
    UINavigationController *pri = [self primaryNav];
    UINavigationController *sec = [self secondaryNav];
    UIViewController *rightFlutter = XPFindActiveFlutterVC(sec, 0);
    UIViewController *leftFlutter = XPFindActiveFlutterVC(pri, 0);
    if (rightFlutter && leftFlutter && self.activeSide == 1) {
        XPDetachFlutterContainer(rightFlutter);
        XPAttachFlutterContainer(leftFlutter);
        self.activeSide = 0;
    }
}

- (void)refreshActiveFlutterViewport {
    if (![self isDualFlutterActive]) return;
    UINavigationController *pane = (self.activeSide == 0) ? [self primaryNav] : [self secondaryNav];
    UIViewController *activeFlutter = XPFindActiveFlutterVC(pane, 0);
    if (activeFlutter) {
        SEL metricsSel = NSSelectorFromString(@"updateViewportMetrics");
        if ([activeFlutter respondsToSelector:metricsSel]) {
            ((void (*)(id, SEL))objc_msgSend)(activeFlutter, metricsSel);
        }
    }
    [self syncCoversForDualPane:YES];
}

@end

static XPSplitFlutterFocusCoordinator *XPGetSplitFocusCoordinator(UIViewController *host, BOOL create) {
    if (!host) return nil;
    XPSplitFlutterFocusCoordinator *coord = objc_getAssociatedObject(host, kXPSplitFocusCoordKey);
    if (!coord && create) {
        coord = [[XPSplitFlutterFocusCoordinator alloc] initWithHostVC:host];
        objc_setAssociatedObject(host, kXPSplitFocusCoordKey, coord, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return coord;
}

static void XPNotifyFlutterFocusBeforeClose(UIViewController *host) {
    XPSplitFlutterFocusCoordinator *coord = XPGetSplitFocusCoordinator(host, NO);
    if (coord) {
        [coord prepareForClosingSecondary];
    }
}

static void XPUpdateFlutterFocusAfterResize(UIViewController *host) {
    XPSplitFlutterFocusCoordinator *coord = XPGetSplitFocusCoordinator(host, NO);
    if (coord) {
        [coord refreshActiveFlutterViewport];
    }
}

static CGFloat XPFixedMessagesPrimaryWidthForTotalWidth(CGFloat totalWidth) {
    if (totalWidth <= 0.0) return 300.0;
    // Fixed small conversation list (~28%, 280-340pt) on the left, large chat (~72%, >= 540pt) on the right.
    CGFloat pw = floor(totalWidth * 0.28);
    if (pw < 280.0) pw = 280.0;
    if (pw > 340.0) pw = 340.0;
    if (totalWidth - pw < 540.0) {
        pw = MAX(260.0, totalWidth - 540.0);
    }
    return pw;
}

static BOOL XPIsMessagesTabRootVC(UIViewController *vc) {
    if (!vc) return NO;
    if ([vc isKindOfClass:[UITabBarController class]]) return YES;
    NSString *cls = NSStringFromClass([vc class]);
    return ([cls containsString:@"TabBar"] ||
            [cls containsString:@"ConversationList"] ||
            [cls containsString:@"ListMessage"] ||
            [cls containsString:@"MessageCenter"]);
}

static BOOL XPIsMessagesSplitHost(UIViewController *host) {
    if (!host) return NO;
    if (XPGetSplitFocusCoordinator(host, NO) != nil) return YES;
    if ([host respondsToSelector:@selector(primaryNavigationController)]) {
        UINavigationController *pri = ((id (*)(id, SEL))objc_msgSend)(host, @selector(primaryNavigationController));
        if (pri && XPIsMessagesTabRootVC(pri.topViewController)) return YES;
    }
    return NO;
}

static IMP orig_FMSplitRouter_tryPush = NULL;
static BOOL hook_FMSplitRouter_tryPush(id self, SEL _cmd, UIViewController *targetVC, UINavigationController *fromNav, NSURL *routeURL, NSDictionary *routeQuery, BOOL animated) {
    // Enable Scheme A dual-pane for Messages Tab (Flutter) -> Chat Detail (Flutter) on wide iPad.
    // Note: check XPActiveWindowSize().width (NOT fromNav.view.bounds.size.width), because when a chat
    // is already open, fromNav is priNav whose width is ~300pt (< 860pt)!
    CGFloat winW = XPActiveWindowSize().width;
    if (XPIsPadDevice() && targetVC && fromNav && fromNav.isViewLoaded &&
        winW >= 860.0 && XPIsMessageDetailTargetURL(routeURL)) {
        Class hostCls = objc_getClass("FMSplitHostViewController");
        UIViewController *existingHost = nil;
        if (hostCls) {
            SEL hostForSel = NSSelectorFromString(@"hostForViewController:");
            if ([hostCls respondsToSelector:hostForSel]) {
                existingHost = ((id (*)(id, SEL, id))objc_msgSend)(hostCls, hostForSel, fromNav);
            }
            if (!existingHost && [fromNav.topViewController isKindOfClass:hostCls]) {
                existingHost = fromNav.topViewController;
            }
            if (!existingHost) {
                UIViewController *p = fromNav.parentViewController;
                while (p) {
                    if ([p isKindOfClass:hostCls]) {
                        existingHost = p;
                        break;
                    }
                    p = p.parentViewController;
                }
            }
        }
        if (existingHost) {
            XPSplitFlutterFocusCoordinator *coord = XPGetSplitFocusCoordinator(existingHost, YES);
            UINavigationController *priNav = [coord primaryNav];
            UINavigationController *secNav = [coord secondaryNav];
            if (coord.activeSide == 0) {
                [coord captureLeftSnapshotNow];
                UIViewController *leftFlutter = XPFindActiveFlutterVC(priNav, 0);
                if (leftFlutter) XPDetachFlutterContainer(leftFlutter);
            } else {
                UIViewController *oldRightFlutter = XPFindActiveFlutterVC(secNav, 0);
                if (oldRightFlutter) XPDetachFlutterContainer(oldRightFlutter);
            }
            SEL showSecSel = NSSelectorFromString(@"showSecondaryViewController:animated:");
            if ([existingHost respondsToSelector:showSecSel]) {
                ((void (*)(id, SEL, id, BOOL))objc_msgSend)(existingHost, showSecSel, targetVC, NO);
            }
            secNav = [coord secondaryNav];
            if (secNav && secNav.topViewController != targetVC) {
                [secNav setViewControllers:@[targetVC] animated:NO];
            }
            UIViewController *newRightFlutter = XPFindActiveFlutterVC(secNav, 0);
            if (newRightFlutter) {
                XPAttachFlutterContainer(newRightFlutter);
            }
            coord.activeSide = 1;
            coord.switching = NO;
            coord.switchGen++;
            [coord syncCoversForDualPane:YES];
            if ([existingHost respondsToSelector:@selector(performPaneLayout)]) {
                ((void (*)(id, SEL))objc_msgSend)(existingHost, @selector(performPaneLayout));
            }
            XPSyncSplitDividerForHost(existingHost);
            return YES;
        }
        if (fromNav.viewControllers.count == 1 && XPIsMessagesTabRootVC(fromNav.topViewController) && hostCls) {
            UIViewController *primaryRoot = fromNav.topViewController;
            SEL initPriSel = NSSelectorFromString(@"initWithPrimaryViewController:");
            if ([hostCls instancesRespondToSelector:initPriSel]) {
                CGFloat w = fromNav.view.bounds.size.width;
                if (w < 860.0) w = winW;
                CGFloat pw = XPFixedMessagesPrimaryWidthForTotalWidth(w);

                // Capture crisp 1:1 snapshot BEFORE reparenting/resizing primaryRoot so Metal surface is 100% painted
                UIImage *preResizeLeftSnap = primaryRoot.isViewLoaded ? XPCaptureCrispPaneSnapshot(primaryRoot.view) : nil;

                UIViewController *splitHost = ((id (*)(id, SEL, id))objc_msgSend)([hostCls alloc], initPriSel, primaryRoot);
                if (splitHost) {
                    double frac = (double)pw / (double)w;
                    SEL setDrawerSel = NSSelectorFromString(@"setFm_drawerPresentation:");
                    if ([splitHost respondsToSelector:setDrawerSel]) {
                        ((void (*)(id, SEL, BOOL))objc_msgSend)(splitHost, setDrawerSel, NO);
                    }
                    SEL setMinPri = NSSelectorFromString(@"setMinimumPrimaryWidth:");
                    SEL setMinSec = NSSelectorFromString(@"setMinimumSecondaryWidth:");
                    SEL cfgSel = NSSelectorFromString(@"configurePrimaryWidthFraction:showsTargetWhenSinglePage:reservesTargetHeaderTopInset:");
                    if ([splitHost respondsToSelector:setMinPri]) ((void (*)(id, SEL, double))objc_msgSend)(splitHost, setMinPri, 240.0);
                    if ([splitHost respondsToSelector:setMinSec]) ((void (*)(id, SEL, double))objc_msgSend)(splitHost, setMinSec, 360.0);
                    if ([splitHost respondsToSelector:cfgSel]) ((void (*)(id, SEL, double, BOOL, BOOL))objc_msgSend)(splitHost, cfgSel, frac, YES, NO);

                    [fromNav setViewControllers:@[splitHost] animated:NO];

                    XPSplitFlutterFocusCoordinator *coord = XPGetSplitFocusCoordinator(splitHost, YES);
                    if (preResizeLeftSnap) {
                        coord.leftCover.snapshotView.image = preResizeLeftSnap;
                    }
                    UINavigationController *priNav = [coord primaryNav];
                    if (priNav && priNav.isViewLoaded) {
                        UIViewController *leftFlutter = XPFindActiveFlutterVC(priNav, 0);
                        if (!preResizeLeftSnap) {
                            [coord captureLeftSnapshotNow];
                        }
                        if (leftFlutter) XPDetachFlutterContainer(leftFlutter);
                    }

                    SEL showSecSel = NSSelectorFromString(@"showSecondaryViewController:animated:");
                    if ([splitHost respondsToSelector:showSecSel]) {
                        ((void (*)(id, SEL, id, BOOL))objc_msgSend)(splitHost, showSecSel, targetVC, animated);
                    }
                    UIViewController *newRightFlutter = XPFindActiveFlutterVC([coord secondaryNav], 0);
                    if (newRightFlutter) {
                        XPAttachFlutterContainer(newRightFlutter);
                    }
                    coord.activeSide = 1;
                    [coord syncCoversForDualPane:YES];
                    XPSyncSplitDividerForHost(splitHost);
                    return YES;
                }
            }
        }
    }
    return orig_FMSplitRouter_tryPush
        ? ((BOOL (*)(id, SEL, id, id, id, id, BOOL))orig_FMSplitRouter_tryPush)(self, _cmd, targetVC, fromNav, routeURL, routeQuery, animated)
        : NO;
}

static IMP orig_FMSplitRouter_ruleForSource = NULL;
static id hook_FMSplitRouter_ruleForSource(id self, SEL _cmd, UIViewController *source, NSURL *targetURL) {
    return orig_FMSplitRouter_ruleForSource
        ? ((id (*)(id, SEL, id, id))orig_FMSplitRouter_ruleForSource)(self, _cmd, source, targetURL)
        : nil;
}

static IMP orig_FMSplit_resolvePrimarySecondary = NULL;
static BOOL hook_FMSplit_resolvePrimarySecondary(UIViewController *self, SEL _cmd, CGRect *primaryFrame, CGRect *secondaryFrame) {
    if (!XPIsPadDevice()) {
        return orig_FMSplit_resolvePrimarySecondary
            ? ((BOOL (*)(id, SEL, CGRect *, CGRect *))orig_FMSplit_resolvePrimarySecondary)(self, _cmd, primaryFrame, secondaryFrame)
            : NO;
    }
    CGRect bounds = self.view.bounds;
    if (bounds.size.width < 860.0) {
        if (primaryFrame) *primaryFrame = bounds;
        if (secondaryFrame) *secondaryFrame = CGRectZero;
        return NO;
    }
    BOOL origRes = ((BOOL (*)(id, SEL, CGRect *, CGRect *))orig_FMSplit_resolvePrimarySecondary)(self, _cmd, primaryFrame, secondaryFrame);
    UINavigationController *secNav = [self respondsToSelector:@selector(secondaryNavigationController)]
        ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(secondaryNavigationController))
        : nil;
    if ((origRes || (secNav && secNav.viewControllers.count > 0)) && primaryFrame && secondaryFrame) {
        CGFloat pw = XPIsMessagesSplitHost(self)
            ? XPFixedMessagesPrimaryWidthForTotalWidth(bounds.size.width)
            : XPPrimaryPaneWidthForTotalWidth(bounds.size.width);
        *primaryFrame = CGRectMake(0.0, 0.0, pw, bounds.size.height);
        *secondaryFrame = CGRectMake(pw, 0.0, bounds.size.width - pw, bounds.size.height);
        return YES;
    }
    return origRes;
}

static void XPSyncSplitDividerForHost(UIViewController *self) {
    if (!XPIsPadDevice() || !self.isViewLoaded) return;
    CGRect bounds = self.view.bounds;
    UINavigationController *priNav = [self respondsToSelector:@selector(primaryNavigationController)]
        ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(primaryNavigationController))
        : nil;
    UINavigationController *secNav = [self respondsToSelector:@selector(secondaryNavigationController)]
        ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(secondaryNavigationController))
        : nil;
    UIView *sep = [self respondsToSelector:@selector(separatorView)]
        ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(separatorView))
        : nil;
    BOOL dual = (bounds.size.width >= 860.0 &&
                 ((sep && !sep.hidden) ||
                  (secNav && secNav.isViewLoaded && !secNav.view.hidden && secNav.viewControllers.count > 0)));
    BOOL isMsgSplit = XPIsMessagesSplitHost(self);
    CGFloat splitX = (dual && priNav && priNav.isViewLoaded && priNav.view.frame.size.width > 100.0)
        ? CGRectGetMaxX(priNav.view.frame)
        : (isMsgSplit ? XPFixedMessagesPrimaryWidthForTotalWidth(bounds.size.width) : XPPrimaryPaneWidthForTotalWidth(bounds.size.width));
    // Messages split uses fixed small-left / large-right ratio without draggable handle;
    // Native + Flutter split (e.g. XDetail -> 聊一聊) keeps the seamless draggable divider.
    XPUpdateSplitDividerInHost(self, (dual && !isMsgSplit), splitX);
    XPSplitFlutterFocusCoordinator *coord = XPGetSplitFocusCoordinator(self, NO);
    if (coord) {
        [coord syncCoversForDualPane:dual];
    }
}

static IMP orig_FMSplit_performPaneLayout = NULL;
static void hook_FMSplit_performPaneLayout(UIViewController *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_FMSplit_performPaneLayout)(self, _cmd);
    XPSyncSplitDividerForHost(self);
}

static IMP orig_FMSplit_viewDidLayout = NULL;
static void hook_FMSplit_viewDidLayout(UIViewController *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_FMSplit_viewDidLayout)(self, _cmd);
    XPSyncSplitDividerForHost(self);
}

static IMP orig_FMRoot_tabBarDidSelect = NULL;
static void hook_FMRoot_tabBarDidSelect(UIViewController *self, SEL _cmd, id tabBar, NSInteger index) {
    ((void (*)(id, SEL, id, NSInteger))orig_FMRoot_tabBarDidSelect)(self, _cmd, tabBar, index);
    if (!XPIsPadDevice()) return;
    // If switching tabs while rootNav has an active Messages split host, close the secondary chat pane
    // so non-Messages tabs (首页 / 同城 / 我的) immediately return to full width.
    UINavigationController *rootNav = [self respondsToSelector:@selector(rootNav)]
        ? ((id (*)(id, SEL))objc_msgSend)(self, @selector(rootNav))
        : nil;
    if (rootNav && [rootNav isKindOfClass:[UINavigationController class]]) {
        for (UIViewController *vc in rootNav.viewControllers) {
            if ([NSStringFromClass([vc class]) isEqualToString:@"FMSplitHostViewController"]) {
                SEL closeSel = NSSelectorFromString(@"closeSecondaryAnimated:");
                if ([vc respondsToSelector:closeSel] && XPHasActiveSplitSecondaryInVC(vc)) {
                    XPNotifyFlutterFocusBeforeClose(vc);
                    ((void (*)(id, SEL, BOOL))objc_msgSend)(vc, closeSel, NO);
                }
            }
        }
    }
}

static IMP orig_FMSplit_preferredFraction = NULL;
static double hook_FMSplit_preferredFraction(UIViewController *self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_FMSplit_preferredFraction) {
        return ((double (*)(id, SEL))orig_FMSplit_preferredFraction)(self, _cmd);
    }
    CGFloat w = self.isViewLoaded ? self.view.bounds.size.width : XPActiveWindowSize().width;
    if (w >= 860.0) {
        CGFloat pw = XPIsMessagesSplitHost(self)
            ? XPFixedMessagesPrimaryWidthForTotalWidth(w)
            : XPPrimaryPaneWidthForTotalWidth(w);
        return pw / w;
    }
    return XPIsMessagesSplitHost(self) ? 0.28 : ((gXPCustomSplitFraction >= 0.18 && gXPCustomSplitFraction <= 0.88) ? gXPCustomSplitFraction : 0.28);
}

static IMP orig_FMSplit_minPrimaryWidth = NULL;
static double hook_FMSplit_minPrimaryWidth(id self, SEL _cmd) {
    double origMin = ((double (*)(id, SEL))orig_FMSplit_minPrimaryWidth)(self, _cmd);
    if (!XPIsPadDevice()) return origMin;
    return 240.0;
}

static IMP orig_FMSplit_configureFraction = NULL;
static void hook_FMSplit_configureFraction(UIViewController *self, SEL _cmd, double fraction, BOOL showsTarget, BOOL reservesInset) {
    if (XPIsPadDevice()) {
        CGFloat w = self.isViewLoaded ? self.view.bounds.size.width : XPActiveWindowSize().width;
        fraction = (w >= 860.0) ? (XPPrimaryPaneWidthForTotalWidth(w) / w) : 0.28;
    }
    ((void (*)(id, SEL, double, BOOL, BOOL))orig_FMSplit_configureFraction)(self, _cmd, fraction, showsTarget, reservesInset);
}

static IMP orig_FMSplitRule_preferredFraction = NULL;
static double hook_FMSplitRule_preferredFraction(id self, SEL _cmd) {
    double orig = ((double (*)(id, SEL))orig_FMSplitRule_preferredFraction)(self, _cmd);
    if (!XPIsPadDevice()) return orig;
    CGFloat w = XPActiveWindowSize().width;
    return (w >= 860.0) ? (XPPrimaryPaneWidthForTotalWidth(w) / w) : 0.28;
}

static IMP orig_FMSplitRule_setPreferredFraction = NULL;
static void hook_FMSplitRule_setPreferredFraction(id self, SEL _cmd, double fraction) {
    if (XPIsPadDevice()) {
        CGFloat w = XPActiveWindowSize().width;
        fraction = (w >= 860.0) ? (XPPrimaryPaneWidthForTotalWidth(w) / w) : 0.28;
    }
    ((void (*)(id, SEL, double))orig_FMSplitRule_setPreferredFraction)(self, _cmd, fraction);
}

static IMP orig_FMSplit_orientations = NULL;
static NSUInteger hook_FMSplit_orientations(id self, SEL _cmd) {
    if (XPIsPadDevice()) {
        return UIInterfaceOrientationMaskAll;
    }
    return ((NSUInteger (*)(id, SEL))orig_FMSplit_orientations)(self, _cmd);
}

// Also support ParallelViewController (FMParallelNavigationModeViewControllerForiPad) if used
static IMP orig_Parallel_halfWidth = NULL;
static CGFloat hook_Parallel_halfWidth(UIViewController *self, SEL _cmd) {
    if (!XPIsPadDevice() || !self.isViewLoaded) {
        return orig_Parallel_halfWidth ? ((CGFloat (*)(id, SEL))orig_Parallel_halfWidth)(self, _cmd) : 0.0;
    }
    CGFloat w = self.view.bounds.size.width;
    if (w >= 860.0) return XPPrimaryPaneWidthForTotalWidth(w);
    return orig_Parallel_halfWidth ? ((CGFloat (*)(id, SEL))orig_Parallel_halfWidth)(self, _cmd) : (w * 0.5);
}

static IMP orig_Parallel_rightViewFrame = NULL;
static CGRect hook_Parallel_rightViewFrame(UIViewController *self, SEL _cmd) {
    if (!XPIsPadDevice() || !self.isViewLoaded) {
        return orig_Parallel_rightViewFrame ? ((CGRect (*)(id, SEL))orig_Parallel_rightViewFrame)(self, _cmd) : CGRectZero;
    }
    CGRect b = self.view.bounds;
    if (b.size.width >= 860.0) {
        CGFloat pw = XPPrimaryPaneWidthForTotalWidth(b.size.width);
        CGFloat hinge = 1.0;
        XPUpdateSplitDividerInHost(self, YES, pw);
        return CGRectMake(pw + hinge, 0.0, b.size.width - pw - hinge, b.size.height);
    }
    XPUpdateSplitDividerInHost(self, NO, 0.0);
    return orig_Parallel_rightViewFrame ? ((CGRect (*)(id, SEL))orig_Parallel_rightViewFrame)(self, _cmd) : b;
}

// ---------------------------------------------------------------------------
// 4b. Item Detail Duplicate Top-Left Back Arrow Fix (XDetail)
// ---------------------------------------------------------------------------
static const void *kXPHiddenDupBackKey = &kXPHiddenDupBackKey;

static BOOL XPIsXDetailInsideSideNav(UIView *v) {
    UIView *cur = v;
    while (cur) {
        if ([NSStringFromClass([cur class]) containsString:@"XDetailSideNavigationView"]) {
            return YES;
        }
        cur = cur.superview;
    }
    return NO;
}

static BOOL XPIsXDetailAppBarButton(UIView *v) {
    if (!v) return NO;
    NSString *cls = NSStringFromClass([v class]);
    return ([cls containsString:@"AppBarImageItemView"] ||
            [cls containsString:@"PCAppBarImageItemView"]);
}

static BOOL XPIsXDetailBackButtonCandidate(UIView *v) {
    if (!v) return NO;
    NSString *cls = NSStringFromClass([v class]);
    if ([cls containsString:@"AppBarImageItemView"] ||
        [cls containsString:@"PCAppBarImageItemView"] ||
        [cls containsString:@"XDetailSideNavigationSlot"] ||
        [cls containsString:@"BackgroundButton"] ||
        [cls isEqualToString:@"_UIButtonBarButton"] ||
        [v isKindOfClass:[UIButton class]]) {
        return YES;
    }
    // XDetailSideNavigationView draws a thin gray "chevron.left" SF Symbol on a UIImageView
    if ([v isKindOfClass:[UIImageView class]] && XPIsXDetailInsideSideNav(v)) {
        return YES;
    }
    return NO;
}

static void XPCollectTopLeftBackCandidates(UIView *view, UIView *rootView, NSMutableArray<UIView *> *out, int depth) {
    if (!view || depth > 12) return;
    if (view != rootView) {
        NSString *cls = NSStringFromClass([view class]);
        if ([cls containsString:@"AppBarSearchBar"] ||
            [view isKindOfClass:[UICollectionView class]] ||
            [view isKindOfClass:[UITableView class]]) {
            return;
        }
        BOOL wasHiddenByUs = [objc_getAssociatedObject(view, kXPHiddenDupBackKey) boolValue];
        if (!wasHiddenByUs && (view.hidden || view.alpha < 0.08)) {
            return;
        }
        CGRect rect = [view convertRect:view.bounds toView:rootView];
        if (rect.size.width >= 10.0 && rect.size.width <= 60.0 &&
            rect.size.height >= 10.0 && rect.size.height <= 60.0 &&
            rect.origin.x >= -8.0 && rect.origin.x < 76.0 &&
            rect.origin.y >= 0.0 && rect.origin.y < 115.0 &&
            XPIsXDetailBackButtonCandidate(view)) {
            BOOL hasAncestor = NO;
            for (UIView *existing in out) {
                if ([view isDescendantOfView:existing]) {
                    hasAncestor = YES;
                    break;
                }
            }
            if (!hasAncestor) {
                [out addObject:view];
                return;
            }
        }
    }
    for (UIView *sub in view.subviews) {
        XPCollectTopLeftBackCandidates(sub, rootView, out, depth + 1);
    }
}

static void XPDeduplicateXDetailBackButtons(UIView *rootView) {
    if (!XPIsPadDevice() || !rootView || !rootView.window) return;
    NSMutableArray<UIView *> *candidates = [NSMutableArray array];
    XPCollectTopLeftBackCandidates(rootView, rootView, candidates, 0);
    if (candidates.count == 0) return;

    // Restore any previously hidden-by-us candidate so we re-evaluate cleanly after scroll/layout changes
    NSMutableArray<UIView *> *active = [NSMutableArray array];
    BOOL hasVisibleAppBarBack = NO;
    for (UIView *v in candidates) {
        if ([objc_getAssociatedObject(v, kXPHiddenDupBackKey) boolValue]) {
            v.hidden = NO;
            objc_setAssociatedObject(v, kXPHiddenDupBackKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!v.hidden && v.alpha >= 0.08) {
            [active addObject:v];
            if (XPIsXDetailAppBarButton(v)) {
                hasVisibleAppBarBack = YES;
            }
        }
    }
    if (active.count < 2) return;

    // If AppBar already renders its bold black back button at top-left, hide XDetailSideNavigationView's
    // overlapping thin gray chevron.left icon so only one crisp "<" remains.
    if (hasVisibleAppBarBack) {
        for (UIView *v in active) {
            if (XPIsXDetailInsideSideNav(v) && !XPIsXDetailAppBarButton(v)) {
                v.hidden = YES;
                objc_setAssociatedObject(v, kXPHiddenDupBackKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }

    // Deduplicate any remaining overlapping top-left back buttons (keep frontmost AppBar button)
    for (NSInteger i = (NSInteger)active.count - 1; i >= 0; i--) {
        UIView *keeper = active[i];
        if (keeper.hidden) continue;
        CGRect kr = [keeper convertRect:keeper.bounds toView:rootView];
        for (NSInteger j = i - 1; j >= 0; j--) {
            UIView *other = active[j];
            if (other.hidden) continue;
            CGRect orRect = [other convertRect:other.bounds toView:rootView];
            CGFloat dx = fabs(CGRectGetMidX(kr) - CGRectGetMidX(orRect));
            CGFloat dy = fabs(CGRectGetMidY(kr) - CGRectGetMidY(orRect));
            if (dx < 40.0 && dy < 28.0) {
                other.hidden = YES;
                objc_setAssociatedObject(other, kXPHiddenDupBackKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
    }
}

static UIView *XPFindXDetailRootViewFromView(UIView *view) {
    // Walk UP to the outermost XDetailAdaptiveViewController (which owns BOTH XDetailViewController
    // and XDetailSideNavigationView), falling back to XDetailViewController if standalone.
    UIView *best = nil;
    UIResponder *r = view;
    while (r) {
        if ([r isKindOfClass:[UIViewController class]]) {
            NSString *cls = NSStringFromClass([r class]);
            if ([cls isEqualToString:@"XDetailAdaptiveViewController"]) {
                UIViewController *vc = (UIViewController *)r;
                if (vc.isViewLoaded) best = vc.view;
            } else if ([cls isEqualToString:@"XDetailViewController"] && !best) {
                UIViewController *vc = (UIViewController *)r;
                if (vc.isViewLoaded) best = vc.view;
            }
        }
        r = r.nextResponder;
    }
    return best;
}

static IMP orig_XDetailVC_viewDidLayout = NULL;
static void hook_XDetailVC_viewDidLayout(UIViewController *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_XDetailVC_viewDidLayout)(self, _cmd);
    if (self.isViewLoaded) {
        UIView *root = XPFindXDetailRootViewFromView(self.view) ?: self.view;
        XPDeduplicateXDetailBackButtons(root);
    }
}

static IMP orig_XDetailAdaptiveVC_viewDidLayout = NULL;
static void hook_XDetailAdaptiveVC_viewDidLayout(UIViewController *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_XDetailAdaptiveVC_viewDidLayout)(self, _cmd);
    if (self.isViewLoaded) {
        XPDeduplicateXDetailBackButtons(self.view);
    }
}

static IMP orig_XDetailSideNav_layoutSubviews = NULL;
static void hook_XDetailSideNav_layoutSubviews(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_XDetailSideNav_layoutSubviews)(self, _cmd);
    UIView *detailRoot = XPFindXDetailRootViewFromView(self) ?: self.superview;
    if (detailRoot) {
        XPDeduplicateXDetailBackButtons(detailRoot);
    }
}

static IMP orig_XDetailAppBar_layoutSubviews = NULL;
static void hook_XDetailAppBar_layoutSubviews(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_XDetailAppBar_layoutSubviews)(self, _cmd);
    UIView *detailRoot = XPFindXDetailRootViewFromView(self);
    if (detailRoot) {
        XPDeduplicateXDetailBackButtons(detailRoot);
    }
}

static IMP orig_XDetailGradAppBar_layoutSubviews = NULL;
static void hook_XDetailGradAppBar_layoutSubviews(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_XDetailGradAppBar_layoutSubviews)(self, _cmd);
    UIView *detailRoot = XPFindXDetailRootViewFromView(self);
    if (detailRoot) {
        XPDeduplicateXDetailBackButtons(detailRoot);
    }
}

// FMDrawerPresentationView overlays a foldableBackGroup ("chevron.left" 20pt Regular)
// on top of pushed pages like XDetail, producing a duplicate "<<" arrow. Hide it when
// the presented page already provides its own navigation/back bar.
static void XPHideRedundantDrawerBackButton(UIView *drawerView) {
    if (!XPIsPadDevice() || !drawerView) return;
    SEL backGroupSel = NSSelectorFromString(@"foldableBackGroup");
    if (![drawerView respondsToSelector:backGroupSel]) return;
    UIView *backGroup = ((id (*)(id, SEL))objc_msgSend)(drawerView, backGroupSel);
    if (!backGroup) return;

    BOOL shouldHide = NO;
    SEL navSel = NSSelectorFromString(@"navigationController");
    if ([drawerView respondsToSelector:navSel]) {
        UINavigationController *nav = ((id (*)(id, SEL))objc_msgSend)(drawerView, navSel);
        UIViewController *topVC = nav.topViewController;
        if (topVC) {
            NSString *cls = NSStringFromClass([topVC class]);
            if ([cls containsString:@"XDetail"] ||
                [cls containsString:@"Detail"] ||
                [cls containsString:@"FMSplitHostViewController"] ||
                [cls containsString:@"FlutterViewController"] ||
                [cls containsString:@"WebViewController"] ||
                [cls containsString:@"Search"]) {
                shouldHide = YES;
            }
        }
    }
    if (shouldHide) {
        backGroup.hidden = YES;
        backGroup.alpha = 0.0;
        backGroup.userInteractionEnabled = NO;
    }
}

static IMP orig_FMDrawer_updateBackBtn = NULL;
static void hook_FMDrawer_updateBackBtn(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_FMDrawer_updateBackBtn)(self, _cmd);
    XPHideRedundantDrawerBackButton(self);
}

static IMP orig_FMDrawer_layoutSubviews = NULL;
static void hook_FMDrawer_layoutSubviews(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_FMDrawer_layoutSubviews)(self, _cmd);
    XPHideRedundantDrawerBackButton(self);
}

// ---------------------------------------------------------------------------
// 5. Window Metric Providers
// ---------------------------------------------------------------------------
static IMP orig_TBIPadConfig_windowSize = NULL;
static IMP orig_TBIPadConfig_deviceSize = NULL;
static CGSize hook_TBIPadConfig_windowSize(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        IMP orig = sel_isEqual(_cmd, NSSelectorFromString(@"deviceSize")) ? orig_TBIPadConfig_deviceSize : orig_TBIPadConfig_windowSize;
        if (orig) return ((CGSize (*)(id, SEL))orig)(self, _cmd);
    }
    return XPActiveWindowSize();
}

static IMP orig_TBIPadConfig_isIPad = NULL;
static BOOL hook_TBIPadConfig_isIPad(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_TBIPadConfig_isIPad ? ((BOOL (*)(id, SEL))orig_TBIPadConfig_isIPad)(self, _cmd) : NO;
    }
    return YES;
}

static IMP orig_TBIPadConfig_isPortrait = NULL;
static BOOL hook_TBIPadConfig_isPortrait(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_TBIPadConfig_isPortrait) {
        return ((BOOL (*)(id, SEL))orig_TBIPadConfig_isPortrait)(self, _cmd);
    }
    CGSize s = XPActiveWindowSize();
    return s.height >= s.width;
}

static IMP orig_TBIPadConfig_sizeClass = NULL;
static NSUInteger hook_TBIPadConfig_sizeClass(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_TBIPadConfig_sizeClass) {
        return ((NSUInteger (*)(id, SEL))orig_TBIPadConfig_sizeClass)(self, _cmd);
    }
    return XPActiveWindowSize().width >= 675.0 ? 2 : 1;
}

static IMP orig_TBIPadConfig_sizeType = NULL;
static NSUInteger hook_TBIPadConfig_sizeType(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_TBIPadConfig_sizeType) {
        return ((NSUInteger (*)(id, SEL))orig_TBIPadConfig_sizeType)(self, _cmd);
    }
    CGFloat w = XPActiveWindowSize().width;
    if (w < 540.0) return 0;
    if (w < 860.0) return 1;
    return 2;
}

static IMP orig_TBIPadAdaptive_windowSize = NULL;
static IMP orig_TBIPadAdaptive_deviceSize = NULL;
static IMP orig_TBIPadAdaptive_isIPad = NULL;
static IMP orig_TBIPadAdaptive_isPortrait = NULL;
static IMP orig_TBIPadAdaptive_sizeClass = NULL;
static IMP orig_TBIPadAdaptive_sizeType = NULL;

static CGSize hook_TBIPadAdaptive_windowSize(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        IMP orig = sel_isEqual(_cmd, NSSelectorFromString(@"deviceSize")) ? orig_TBIPadAdaptive_deviceSize : orig_TBIPadAdaptive_windowSize;
        if (orig) return ((CGSize (*)(id, SEL))orig)(self, _cmd);
    }
    return XPActiveWindowSize();
}

static BOOL hook_TBIPadAdaptive_isIPad(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_TBIPadAdaptive_isIPad ? ((BOOL (*)(id, SEL))orig_TBIPadAdaptive_isIPad)(self, _cmd) : NO;
    }
    return YES;
}

static BOOL hook_TBIPadAdaptive_isPortrait(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_TBIPadAdaptive_isPortrait) {
        return ((BOOL (*)(id, SEL))orig_TBIPadAdaptive_isPortrait)(self, _cmd);
    }
    CGSize s = XPActiveWindowSize();
    return s.height >= s.width;
}

static NSUInteger hook_TBIPadAdaptive_sizeClass(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_TBIPadAdaptive_sizeClass) {
        return ((NSUInteger (*)(id, SEL))orig_TBIPadAdaptive_sizeClass)(self, _cmd);
    }
    return XPActiveWindowSize().width >= 675.0 ? 2 : 1;
}

static NSUInteger hook_TBIPadAdaptive_sizeType(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_TBIPadAdaptive_sizeType) {
        return ((NSUInteger (*)(id, SEL))orig_TBIPadAdaptive_sizeType)(self, _cmd);
    }
    CGFloat w = XPActiveWindowSize().width;
    if (w < 540.0) return 0;
    if (w < 860.0) return 1;
    return 2;
}

static IMP orig_FMDXIPad_windowSize = NULL;
static IMP orig_FMDXIPad_isIPad = NULL;
static IMP orig_FMDXIPad_isPortrait = NULL;
static IMP orig_FMDXIPad_sizeClass = NULL;
static IMP orig_FMDXIPad_sizeType = NULL;

static CGSize hook_FMDXIPad_windowSize(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_FMDXIPad_windowSize) {
        return ((CGSize (*)(id, SEL))orig_FMDXIPad_windowSize)(self, _cmd);
    }
    return XPActiveWindowSize();
}

static BOOL hook_FMDXIPad_isIPad(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_FMDXIPad_isIPad ? ((BOOL (*)(id, SEL))orig_FMDXIPad_isIPad)(self, _cmd) : NO;
    }
    return YES;
}

static BOOL hook_FMDXIPad_isPortrait(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_FMDXIPad_isPortrait) {
        return ((BOOL (*)(id, SEL))orig_FMDXIPad_isPortrait)(self, _cmd);
    }
    CGSize s = XPActiveWindowSize();
    return s.height >= s.width;
}

static NSUInteger hook_FMDXIPad_sizeClass(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_FMDXIPad_sizeClass) {
        return ((NSUInteger (*)(id, SEL))orig_FMDXIPad_sizeClass)(self, _cmd);
    }
    return XPActiveWindowSize().width >= 675.0 ? 2 : 1;
}

static NSUInteger hook_FMDXIPad_sizeType(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_FMDXIPad_sizeType) {
        return ((NSUInteger (*)(id, SEL))orig_FMDXIPad_sizeType)(self, _cmd);
    }
    CGFloat w = XPActiveWindowSize().width;
    if (w < 540.0) return 0;
    if (w < 860.0) return 1;
    return 2;
}

static IMP orig_AliUI_screenWidth = NULL;
static IMP orig_AliUI_screenHeight = NULL;
static IMP orig_AliUI_maxHorizWidth = NULL;
static IMP orig_AliUI_isIpad = NULL;
static IMP orig_AliUI_enableLandscape = NULL;
static IMP orig_AliUI_enableAutoLayout = NULL;

static double hook_AliUI_screenWidth(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_AliUI_screenWidth) {
        return ((double (*)(id, SEL))orig_AliUI_screenWidth)(self, _cmd);
    }
    return XPActiveWindowSize().width;
}

static double hook_AliUI_screenHeight(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_AliUI_screenHeight) {
        return ((double (*)(id, SEL))orig_AliUI_screenHeight)(self, _cmd);
    }
    return XPActiveWindowSize().height;
}

static double hook_AliUI_maxHorizWidth(id self, SEL _cmd) {
    if (!XPIsPadDevice() && orig_AliUI_maxHorizWidth) {
        return ((double (*)(id, SEL))orig_AliUI_maxHorizWidth)(self, _cmd);
    }
    return XPActiveWindowSize().width;
}

static BOOL hook_AliUI_isIpad(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_AliUI_isIpad ? ((BOOL (*)(id, SEL))orig_AliUI_isIpad)(self, _cmd) : NO;
    }
    return YES;
}

static BOOL hook_AliUI_enableLandscape(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_AliUI_enableLandscape ? ((BOOL (*)(id, SEL))orig_AliUI_enableLandscape)(self, _cmd) : NO;
    }
    return YES;
}

static BOOL hook_AliUI_enableAutoLayout(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_AliUI_enableAutoLayout ? ((BOOL (*)(id, SEL))orig_AliUI_enableAutoLayout)(self, _cmd) : NO;
    }
    return YES;
}

static IMP orig_DXGlobal_isPadMode = NULL;
static BOOL hook_DXGlobal_isPadMode(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_DXGlobal_isPadMode ? ((BOOL (*)(id, SEL))orig_DXGlobal_isPadMode)(self, _cmd) : NO;
    }
    return YES;
}

static IMP orig_TBDGlobal_isPadMode = NULL;
static BOOL hook_TBDGlobal_isPadMode(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_TBDGlobal_isPadMode ? ((BOOL (*)(id, SEL))orig_TBDGlobal_isPadMode)(self, _cmd) : NO;
    }
    return YES;
}

static IMP orig_TBDGlobal_screenWidth = NULL;
static double hook_TBDGlobal_screenWidth(id self, SEL _cmd, id uuid) {
    if (!XPIsPadDevice() && orig_TBDGlobal_screenWidth) {
        return ((double (*)(id, SEL, id))orig_TBDGlobal_screenWidth)(self, _cmd, uuid);
    }
    return XPActiveWindowSize().width;
}

static IMP orig_TBDGlobal_screenHeight = NULL;
static double hook_TBDGlobal_screenHeight(id self, SEL _cmd, id uuid) {
    if (!XPIsPadDevice() && orig_TBDGlobal_screenHeight) {
        return ((double (*)(id, SEL, id))orig_TBDGlobal_screenHeight)(self, _cmd, uuid);
    }
    return XPActiveWindowSize().height;
}

// ---------------------------------------------------------------------------
// 6. Dynamic Multi-Column Waterfall Layouts + Home Pinch-to-Zoom Columns
// ---------------------------------------------------------------------------
static NSInteger gXPHomeColumnDeltaPad = 0;   // <0: pinch out (larger cards, fewer cols), >0: pinch in (more cols)
static NSInteger gXPHomeColumnDeltaPhone = 0;
static NSString *const kXPHomeColumnDeltaKey = @"XianyuPad.HomeColumnDelta";
static NSString *const kXPPhoneHomeColumnDeltaKey = @"XianyuPad.HomeColumnDelta.Phone";
static const void *kXPPinchTargetKey = &kXPPinchTargetKey;
static const void *kXPLastPinchDeltaKey = &kXPLastPinchDeltaKey;
static const void *kXPPinchHUDKey = &kXPPinchHUDKey;
static NSUInteger gXPPinchHUDGen = 0;

static inline NSInteger XPActiveHomeColumnDelta(void) {
    return XPIsPadDevice() ? gXPHomeColumnDeltaPad : gXPHomeColumnDeltaPhone;
}

static inline void XPSetActiveHomeColumnDelta(NSInteger delta) {
    if (XPIsPadDevice()) {
        gXPHomeColumnDeltaPad = delta;
        [[NSUserDefaults standardUserDefaults] setInteger:delta forKey:kXPHomeColumnDeltaKey];
    } else {
        gXPHomeColumnDeltaPhone = delta;
        [[NSUserDefaults standardUserDefaults] setInteger:delta forKey:kXPPhoneHomeColumnDeltaKey];
    }
}

static NSUInteger XPPinchedColumnCountForWidth(CGFloat width) {
    NSUInteger baseCols = XPColumnCountForWidth(width);
    NSInteger minCols = (width < 520.0) ? 1 : 2;
    NSInteger maxCols = (width < 520.0) ? 3 : 6;
    NSInteger target = (NSInteger)baseCols + XPActiveHomeColumnDelta();
    if (target < minCols) target = minCols;
    if (target > maxCols) target = maxCols;
    return (NSUInteger)target;
}

static void XPShowColumnHUDInWindow(UIWindow *win, NSUInteger cols) {
    if (!win) return;
    UILabel *hud = objc_getAssociatedObject(win, kXPPinchHUDKey);
    if (!hud) {
        hud = [[UILabel alloc] init];
        hud.backgroundColor = [[UIColor blackColor] colorWithAlphaComponent:0.72];
        hud.textColor = [UIColor whiteColor];
        hud.font = [UIFont systemFontOfSize:15.0 weight:UIFontWeightSemibold];
        hud.textAlignment = NSTextAlignmentCenter;
        hud.layer.cornerRadius = 16.0;
        hud.layer.masksToBounds = YES;
        hud.userInteractionEnabled = NO;
        hud.alpha = 0.0;
        [win addSubview:hud];
        objc_setAssociatedObject(win, kXPPinchHUDKey, hud, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    hud.text = [NSString stringWithFormat:@"%lu 列", (unsigned long)cols];
    hud.frame = CGRectMake(floor((win.bounds.size.width - 88.0) * 0.5),
                           MAX(68.0, win.safeAreaInsets.top + 16.0),
                           88.0, 32.0);
    [win bringSubviewToFront:hud];
    [UIView animateWithDuration:0.12 animations:^{
        hud.alpha = 1.0;
    }];
    gXPPinchHUDGen++;
    NSUInteger myGen = gXPPinchHUDGen;
    __weak UILabel *weakHUD = hud;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.75 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UILabel *strongHUD = weakHUD;
        if (!strongHUD || myGen != gXPPinchHUDGen) return;
        [UIView animateWithDuration:0.25 animations:^{
            strongHUD.alpha = 0.0;
        }];
    });
}

static void XPClearComponentsInArray(NSArray *items) {
    if (![items isKindOfClass:[NSArray class]]) return;
    SEL setCacheSizeSel = NSSelectorFromString(@"setCacheSize:");
    SEL setViewSizeCacheSel = NSSelectorFromString(@"setViewSizeCache:");
    SEL setForceBindSel = NSSelectorFromString(@"setForceCellToBind:");
    for (id obj in items) {
        if ([obj isKindOfClass:[NSArray class]]) {
            XPClearComponentsInArray((NSArray *)obj);
            continue;
        }
        if ([obj respondsToSelector:setCacheSizeSel]) {
            ((void (*)(id, SEL, CGSize))objc_msgSend)(obj, setCacheSizeSel, CGSizeZero);
        }
        if ([obj respondsToSelector:setViewSizeCacheSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(obj, setViewSizeCacheSel, nil);
        }
        if ([obj respondsToSelector:setForceBindSel]) {
            ((void (*)(id, SEL, BOOL))objc_msgSend)(obj, setForceBindSel, YES);
        }
    }
}

static void XPClearCachedItemSizesInAdapter(id adapter) {
    if (!adapter) return;
    SEL collDataSel = NSSelectorFromString(@"collectionData");
    if ([adapter respondsToSelector:collDataSel]) {
        id dataObj = ((id (*)(id, SEL))objc_msgSend)(adapter, collDataSel);
        if ([dataObj isKindOfClass:[NSArray class]]) {
            XPClearComponentsInArray((NSArray *)dataObj);
        }
    }
    SEL listForSecSel = NSSelectorFromString(@"listForSection:");
    if ([adapter respondsToSelector:listForSecSel]) {
        for (NSInteger sec = 0; sec < 3; sec++) {
            id secItems = ((id (*)(id, SEL, NSInteger))objc_msgSend)(adapter, listForSecSel, sec);
            if ([secItems isKindOfClass:[NSArray class]]) {
                XPClearComponentsInArray((NSArray *)secItems);
            }
        }
    }
}

static void XPRelayoutHomeCollectionView(UICollectionView *cv) {
    if (!cv || !cv.window) return;
    CGFloat w = cv.bounds.size.width;
    if (w < 100.0) return;

    NSUInteger cols = XPPinchedColumnCountForWidth(w);
    objc_setAssociatedObject(cv, kXPLastPinchDeltaKey, @(XPActiveHomeColumnDelta()), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    id delegateObj = cv.delegate;
    id dataSourceObj = cv.dataSource;
    SEL updateWidthSel = NSSelectorFromString(@"updateContainerWidth:");
    SEL refreshLayoutSel = NSSelectorFromString(@"refreshForContainerLayoutChange");
    SEL setColCountSel = NSSelectorFromString(@"setColumnCount:");

    id adapter = nil;
    if ([delegateObj respondsToSelector:updateWidthSel] ||
        [delegateObj respondsToSelector:refreshLayoutSel]) {
        adapter = delegateObj;
    } else if ([dataSourceObj respondsToSelector:updateWidthSel] ||
               [dataSourceObj respondsToSelector:refreshLayoutSel]) {
        adapter = dataSourceObj;
    } else {
        adapter = delegateObj ?: dataSourceObj;
    }

    UICollectionViewLayout *layout = cv.collectionViewLayout;
    if ([layout respondsToSelector:setColCountSel]) {
        ((void (*)(id, SEL, NSUInteger))objc_msgSend)(layout, setColCountSel, cols);
    }

    XPClearCachedItemSizesInAdapter(adapter);
    if (adapter && [adapter respondsToSelector:updateWidthSel]) {
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(adapter, updateWidthSel, w);
    }
    if (adapter && [adapter respondsToSelector:refreshLayoutSel]) {
        ((void (*)(id, SEL))objc_msgSend)(adapter, refreshLayoutSel);
    } else {
        [layout invalidateLayout];
        [cv reloadData];
    }
    [cv setNeedsLayout];
    [cv layoutIfNeeded];
}

@interface XPHomePinchTarget : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UICollectionView *collectionView;
@property (nonatomic, assign) CGFloat anchorScale;
@end

@implementation XPHomePinchTarget
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    (void)gestureRecognizer;
    (void)otherGestureRecognizer;
    return YES;
}

- (void)handlePinch:(UIPinchGestureRecognizer *)pinch {
    UICollectionView *cv = self.collectionView;
    if (!cv || !cv.window) return;
    if (pinch.state == UIGestureRecognizerStateBegan) {
        self.anchorScale = MAX(0.2, pinch.scale);
        return;
    }
    if (pinch.state != UIGestureRecognizerStateChanged) return;
    if (pinch.numberOfTouches < 2) return;

    CGFloat w = cv.bounds.size.width;
    if (w < 100.0) return;
    NSUInteger baseCols = XPColumnCountForWidth(w);
    NSInteger minCols = (w < 520.0) ? 1 : 2;
    NSInteger maxCols = (w < 520.0) ? 3 : 6;
    NSUInteger curCols = XPPinchedColumnCountForWidth(w);

    CGFloat ratio = pinch.scale / MAX(0.2, self.anchorScale);
    NSInteger step = 0;
    if (ratio >= 1.18) {
        // Pinch out (zoom in -> larger cards -> fewer columns)
        step = -1;
    } else if (ratio <= 0.84) {
        // Pinch in (zoom out -> smaller cards -> more columns)
        step = 1;
    } else {
        return;
    }

    self.anchorScale = MAX(0.2, pinch.scale);
    NSInteger nextCols = (NSInteger)curCols + step;
    if (nextCols < minCols) nextCols = minCols;
    if (nextCols > maxCols) nextCols = maxCols;
    if ((NSUInteger)nextCols == curCols) {
        XPShowColumnHUDInWindow(cv.window, curCols);
        return;
    }

    XPSetActiveHomeColumnDelta(nextCols - (NSInteger)baseCols);

    UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [haptic impactOccurred];
    XPRelayoutHomeCollectionView(cv);
    XPShowColumnHUDInWindow(cv.window, (NSUInteger)nextCols);
}
@end

static CGFloat XPEffectiveHomeFeedWidth(void) {
    CGFloat winW = XPActiveWindowSize().width;
    CGFloat w = winW;
    if (XPIsPadDevice() && NSThread.isMainThread && XPIsWideSplitWidth(w)) {
        UIWindow *win = XPActiveKeyWindow();
        if (win && XPHasActiveSplitSecondaryInVC(win.rootViewController)) {
            w = XPPrimaryPaneWidthForTotalWidth(w);
        }
    }
    CGFloat cvW = XPGetLastHomeCVWidth();
    if (cvW >= 100.0 && cvW <= winW + 2.0) {
        return cvW;
    }
    return w;
}

static double XPComputeDXCardWidthAP(id layoutCfgCls, id engine) {
    CGFloat w = XPEffectiveHomeFeedWidth();
    NSUInteger cols = XPPinchedColumnCountForWidth(w);
    double pad = 12.0;
    double gap = 9.0;
    SEL padSel = NSSelectorFromString(@"padding");
    if (layoutCfgCls && [layoutCfgCls respondsToSelector:padSel]) {
        double p = ((double (*)(id, SEL))objc_msgSend)(layoutCfgCls, padSel);
        if (isfinite(p) && p >= 2.0 && p <= 32.0) pad = p;
    }
    SEL colSpaceSel = NSSelectorFromString(@"columnSpacing");
    if (layoutCfgCls && [layoutCfgCls respondsToSelector:colSpaceSel]) {
        double g = ((double (*)(id, SEL))objc_msgSend)(layoutCfgCls, colSpaceSel);
        if (isfinite(g) && g >= 2.0 && g <= 32.0) gap = g;
    }
    double rawNP = (w - pad * 2.0 - gap * (double)(cols > 1 ? cols - 1 : 0)) / (double)MAX((NSUInteger)1, cols);
    rawNP = floor(rawNP);
    // Keep card width <= cvWidth / cols so FMHomeTabPageLayout never spans full-row (column = -1).
    double safeMax = floor((w - 1.0) / (double)MAX((NSUInteger)1, cols));
    if (rawNP > safeMax) rawNP = safeMax;
    if (rawNP < 60.0) rawNP = 60.0;

    Class fmDXSwiftCls = objc_getClass("FMDinamicXSwift");
    SEL np2apSel = NSSelectorFromString(@"fm_DX_NP_2_AP:engine:");
    if (fmDXSwiftCls && [fmDXSwiftCls respondsToSelector:np2apSel]) {
        double ap = ((double (*)(id, SEL, double, id))objc_msgSend)(fmDXSwiftCls, np2apSel, rawNP, engine);
        if (isfinite(ap) && ap > 1.0) {
            return ap;
        }
    }
    Class dxGlobal = objc_getClass("FMDXGlobalConfig");
    BOOL padMode = (dxGlobal && [dxGlobal respondsToSelector:NSSelectorFromString(@"isPadMode")])
        ? ((BOOL (*)(id, SEL))objc_msgSend)(dxGlobal, NSSelectorFromString(@"isPadMode"))
        : XPIsPadDevice();
    if (!padMode && engine && [engine respondsToSelector:@selector(screenRatio)]) {
        double ratio = ((double (*)(id, SEL))objc_msgSend)(engine, NSSelectorFromString(@"screenRatio"));
        if (isfinite(ratio) && ratio > 0.1) {
            return rawNP / ratio;
        }
    }
    return rawNP;
}

static IMP orig_UIScreen_isScreenAdapterDisable = NULL;
static BOOL hook_UIScreen_isScreenAdapterDisable(id self, SEL _cmd) {
    if (!XPIsPadDevice()) {
        return orig_UIScreen_isScreenAdapterDisable
            ? ((BOOL (*)(id, SEL))orig_UIScreen_isScreenAdapterDisable)(self, _cmd)
            : NO;
    }
    return NO;
}

static IMP orig_UIScreen_doubleFeedColumns = NULL;
static NSUInteger hook_UIScreen_doubleFeedColumns(id self, SEL _cmd) {
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0 && orig_UIScreen_doubleFeedColumns) {
        return ((NSUInteger (*)(id, SEL))orig_UIScreen_doubleFeedColumns)(self, _cmd);
    }
    return XPPinchedColumnCountForWidth(XPEffectiveHomeFeedWidth());
}

static IMP orig_UIScreen_doubleFeedColumnsForWidth = NULL;
static NSUInteger hook_UIScreen_doubleFeedColumnsForWidth(id self, SEL _cmd, double width) {
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0 && orig_UIScreen_doubleFeedColumnsForWidth) {
        return ((NSUInteger (*)(id, SEL, double))orig_UIScreen_doubleFeedColumnsForWidth)(self, _cmd, width);
    }
    if (!isfinite(width) || width < 100.0) {
        width = XPEffectiveHomeFeedWidth();
    }
    return XPPinchedColumnCountForWidth(width);
}

static IMP orig_HomeLayoutCfg_colForWidth = NULL;
static NSUInteger hook_HomeLayoutCfg_colForWidth(id self, SEL _cmd, double width) {
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0 && orig_HomeLayoutCfg_colForWidth) {
        return ((NSUInteger (*)(id, SEL, double))orig_HomeLayoutCfg_colForWidth)(self, _cmd, width);
    }
    if (width < 100.0) width = XPEffectiveHomeFeedWidth();
    return XPPinchedColumnCountForWidth(width);
}

static IMP orig_HomeLayoutCfg_col = NULL;
static NSUInteger hook_HomeLayoutCfg_col(id self, SEL _cmd) {
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0 && orig_HomeLayoutCfg_col) {
        return ((NSUInteger (*)(id, SEL))orig_HomeLayoutCfg_col)(self, _cmd);
    }
    return XPPinchedColumnCountForWidth(XPEffectiveHomeFeedWidth());
}

static IMP orig_HomeLayoutCfg_dxCardWidth = NULL;
static double hook_HomeLayoutCfg_dxCardWidth(id self, SEL _cmd, id engine) {
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0 && orig_HomeLayoutCfg_dxCardWidth) {
        return ((double (*)(id, SEL, id))orig_HomeLayoutCfg_dxCardWidth)(self, _cmd, engine);
    }
    return XPComputeDXCardWidthAP(self, engine);
}

static IMP orig_HomeLayoutCfg_dxNewCardWidth = NULL;
static double hook_HomeLayoutCfg_dxNewCardWidth(id self, SEL _cmd, id engine) {
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0 && orig_HomeLayoutCfg_dxNewCardWidth) {
        return ((double (*)(id, SEL, id))orig_HomeLayoutCfg_dxNewCardWidth)(self, _cmd, engine);
    }
    return XPComputeDXCardWidthAP(self, engine);
}

static IMP orig_FY26Inner_colCountForWidth = NULL;
static NSInteger hook_FY26Inner_colCountForWidth(id self, SEL _cmd, double width) {
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0 && orig_FY26Inner_colCountForWidth) {
        return ((NSInteger (*)(id, SEL, double))orig_FY26Inner_colCountForWidth)(self, _cmd, width);
    }
    if (!isfinite(width) || width < 100.0) width = XPEffectiveHomeFeedWidth();
    return (NSInteger)XPPinchedColumnCountForWidth(width);
}

static IMP orig_FY26Inner_dxCardWidth = NULL;
static double hook_FY26Inner_dxCardWidth(id self, SEL _cmd, id tplData) {
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0 && orig_FY26Inner_dxCardWidth) {
        return ((double (*)(id, SEL, id))orig_FY26Inner_dxCardWidth)(self, _cmd, tplData);
    }
    Class homeLayoutCfg = objc_getClass("_TtC8IFMatrix23HomeTabPageLayoutConfig");
    id engine = [self respondsToSelector:NSSelectorFromString(@"dxEngine")]
        ? ((id (*)(id, SEL))objc_msgSend)(self, NSSelectorFromString(@"dxEngine"))
        : nil;
    return XPComputeDXCardWidthAP(homeLayoutCfg, engine);
}

static IMP orig_FMHomeLayout_prepare = NULL;
static void hook_FMHomeLayout_prepare(UICollectionViewLayout *self, SEL _cmd) {
    if (XPIsPadDevice() || XPActiveHomeColumnDelta() != 0) {
        CGFloat w = self.collectionView ? self.collectionView.bounds.size.width : 0.0;
        if (w > 100.0) {
            XPUpdateLastHomeCVWidth(w);
            NSInteger curCols = 2;
            if ([self respondsToSelector:@selector(columnCount)]) {
                curCols = ((NSInteger (*)(id, SEL))objc_msgSend)(self, @selector(columnCount));
            }
            if (curCols >= 1) {
                NSUInteger cols = XPPinchedColumnCountForWidth(w);
                if ([self respondsToSelector:@selector(setColumnCount:)]) {
                    ((void (*)(id, SEL, NSUInteger))objc_msgSend)(self, @selector(setColumnCount:), cols);
                }
            }
        }
    }
    ((void (*)(id, SEL))orig_FMHomeLayout_prepare)(self, _cmd);
}

static IMP orig_DXWaterfall_prepare = NULL;
static void hook_DXWaterfall_prepare(UICollectionViewLayout *self, SEL _cmd) {
    if (XPIsPadDevice() || XPActiveHomeColumnDelta() != 0) {
        CGFloat w = self.collectionView ? self.collectionView.bounds.size.width : 0.0;
        if (w > 100.0 && [self respondsToSelector:@selector(columnCount)]) {
            int curCols = ((int (*)(id, SEL))objc_msgSend)(self, @selector(columnCount));
            if (curCols >= 1) {
                int newCols = (int)XPPinchedColumnCountForWidth(w);
                if ([self respondsToSelector:@selector(setColumnCount:)]) {
                    ((void (*)(id, SEL, int))objc_msgSend)(self, @selector(setColumnCount:), newCols);
                }
                if ([self respondsToSelector:@selector(setRecyclerWidth:)]) {
                    ((void (*)(id, SEL, double))objc_msgSend)(self, @selector(setRecyclerWidth:), (double)w);
                }
            }
        }
    }
    ((void (*)(id, SEL))orig_DXWaterfall_prepare)(self, _cmd);
}

static IMP orig_DXWaterfall_shouldInvalidate = NULL;
static BOOL hook_DXWaterfall_shouldInvalidate(UICollectionViewLayout *self, SEL _cmd, CGRect newBounds) {
    if ((XPIsPadDevice() || XPActiveHomeColumnDelta() != 0) &&
        self.collectionView && fabs(newBounds.size.width - self.collectionView.bounds.size.width) > 1.0) {
        return YES;
    }
    return ((BOOL (*)(id, SEL, CGRect))orig_DXWaterfall_shouldInvalidate)(self, _cmd, newBounds);
}

static IMP orig_NCWaterfall_numCols = NULL;
static NSInteger hook_NCWaterfall_numCols(UICollectionViewLayout *self, SEL _cmd) {
    NSInteger origCols = ((NSInteger (*)(id, SEL))orig_NCWaterfall_numCols)(self, _cmd);
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0) return origCols;
    CGFloat w = self.collectionView ? self.collectionView.bounds.size.width : 0.0;
    if (origCols >= 1 && w > 100.0) {
        return (NSInteger)XPPinchedColumnCountForWidth(w);
    }
    return origCols;
}

static IMP orig_NCWaterfall_shouldInvalidate = NULL;
static BOOL hook_NCWaterfall_shouldInvalidate(UICollectionViewLayout *self, SEL _cmd, CGRect newBounds) {
    if ((XPIsPadDevice() || XPActiveHomeColumnDelta() != 0) &&
        self.collectionView && fabs(newBounds.size.width - self.collectionView.bounds.size.width) > 1.0) {
        return YES;
    }
    return ((BOOL (*)(id, SEL, CGRect))orig_NCWaterfall_shouldInvalidate)(self, _cmd, newBounds);
}

static IMP orig_XSWaterfall_prepare = NULL;
static void hook_XSWaterfall_prepare(UICollectionViewLayout *self, SEL _cmd) {
    if (XPIsPadDevice() || XPActiveHomeColumnDelta() != 0) {
        CGFloat w = self.collectionView ? self.collectionView.bounds.size.width : 0.0;
        if (w > 100.0 && [self respondsToSelector:@selector(columnCount)]) {
            NSInteger curCols = ((NSInteger (*)(id, SEL))objc_msgSend)(self, @selector(columnCount));
            if (curCols >= 1 && [self respondsToSelector:@selector(setColumnCount:)]) {
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(self, @selector(setColumnCount:), (NSInteger)XPPinchedColumnCountForWidth(w));
            }
        }
    }
    ((void (*)(id, SEL))orig_XSWaterfall_prepare)(self, _cmd);
}

static IMP orig_XSWaterfall_colForSection = NULL;
static NSInteger hook_XSWaterfall_colForSection(UICollectionViewLayout *self, SEL _cmd, NSInteger section) {
    NSInteger origCols = ((NSInteger (*)(id, SEL, NSInteger))orig_XSWaterfall_colForSection)(self, _cmd, section);
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0) return origCols;
    CGFloat w = self.collectionView ? self.collectionView.bounds.size.width : 0.0;
    if (origCols >= 1 && w > 100.0) {
        return (NSInteger)XPPinchedColumnCountForWidth(w);
    }
    return origCols;
}

static IMP orig_XSWaterfall_shouldInvalidate = NULL;
static BOOL hook_XSWaterfall_shouldInvalidate(UICollectionViewLayout *self, SEL _cmd, CGRect newBounds) {
    if ((XPIsPadDevice() || XPActiveHomeColumnDelta() != 0) &&
        self.collectionView && fabs(newBounds.size.width - self.collectionView.bounds.size.width) > 1.0) {
        return YES;
    }
    return ((BOOL (*)(id, SEL, CGRect))orig_XSWaterfall_shouldInvalidate)(self, _cmd, newBounds);
}

static IMP orig_MainSearch_colCount = NULL;
static NSInteger hook_MainSearch_colCount(id self, SEL _cmd, UICollectionView *cv, id layout, NSInteger section) {
    NSInteger origCols = ((NSInteger (*)(id, SEL, id, id, NSInteger))orig_MainSearch_colCount)(self, _cmd, cv, layout, section);
    if (!XPIsPadDevice() && XPActiveHomeColumnDelta() == 0) return origCols;
    CGFloat w = cv ? cv.bounds.size.width : XPActiveWindowSize().width;
    if (origCols >= 1 && w > 100.0) {
        return (NSInteger)XPPinchedColumnCountForWidth(w);
    }
    return origCols;
}

static const void *kXPAccountDXFlagKey = &kXPAccountDXFlagKey;
static const void *kXPAccountCanvasFlagKey = &kXPAccountCanvasFlagKey;
static const void *kXPAccountStyledCellKey = &kXPAccountStyledCellKey;

static void XPApplyAccountCollectionBackground(UICollectionView *cv, BOOL wide) {
    if (!cv) return;
    NSNumber *prev = objc_getAssociatedObject(cv, kXPAccountCanvasFlagKey);
    if (prev && prev.boolValue == wide) return;
    objc_setAssociatedObject(cv, kXPAccountCanvasFlagKey, @(wide), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (wide) {
        if (@available(iOS 13.0, *)) {
            cv.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
                return tc.userInterfaceStyle == UIUserInterfaceStyleDark
                    ? [UIColor systemGroupedBackgroundColor]
                    : [UIColor colorWithRed:0.961 green:0.965 blue:0.973 alpha:1.0];
            }];
        } else {
            cv.backgroundColor = [UIColor colorWithRed:0.961 green:0.965 blue:0.973 alpha:1.0];
        }
    } else {
        cv.backgroundColor = nil;
    }
}

static IMP orig_UICollectionView_layoutSubviews = NULL;
static void hook_UICollectionView_layoutSubviews(UICollectionView *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_UICollectionView_layoutSubviews)(self, _cmd);
    NSString *clsName = NSStringFromClass([self class]);
    NSString *layoutName = NSStringFromClass([self.collectionViewLayout class]);
    BOOL isHomeFeedCV = [layoutName isEqualToString:@"FMHomeTabPageLayout"] ||
                        [layoutName containsString:@"FY26MarketFeedLayout"] ||
                        [clsName containsString:@"HomeTabNative"] ||
                        [clsName containsString:@"FY26HomeInnerPageFeeds"];
    BOOL isWaterfall = isHomeFeedCV ||
                       [layoutName containsString:@"Waterfall"] ||
                       [clsName containsString:@"FMHome"] ||
                       [clsName containsString:@"Search"];

    if (isHomeFeedCV && !objc_getAssociatedObject(self, kXPPinchTargetKey)) {
        XPHomePinchTarget *target = [[XPHomePinchTarget alloc] init];
        target.collectionView = self;
        target.anchorScale = 1.0;
        UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:target action:@selector(handlePinch:)];
        pinch.cancelsTouchesInView = NO;
        pinch.delegate = target;
        [self addGestureRecognizer:pinch];
        objc_setAssociatedObject(self, kXPPinchTargetKey, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(self, kXPLastPinchDeltaKey, @(XPActiveHomeColumnDelta()), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    if (isWaterfall) {
        if (XPIsPadDevice() && XPIsAccountSPNContainerView(self.delegate) && self.bounds.size.width > 100.0) {
            XPApplyAccountCollectionBackground(self, self.bounds.size.width > 820.0);
        }
        if (XPIsPadDevice() || XPActiveHomeColumnDelta() != 0) {
            CGFloat w = self.bounds.size.width;
            if (w > 100.0) {
                if (isHomeFeedCV) {
                    XPUpdateLastHomeCVWidth(w);
                }
                NSInteger curDelta = XPActiveHomeColumnDelta();
                NSNumber *prev = objc_getAssociatedObject(self, kXPLastCollectionWidthKey);
                NSNumber *prevDelta = objc_getAssociatedObject(self, kXPLastPinchDeltaKey);
                BOOL widthChanged = prev && fabs(prev.doubleValue - w) > 1.0;
                BOOL deltaChanged = isHomeFeedCV && prevDelta && (prevDelta.integerValue != curDelta);
                if (!prev) {
                    objc_setAssociatedObject(self, kXPLastCollectionWidthKey, @(w), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                }
                if (widthChanged || deltaChanged) {
                    objc_setAssociatedObject(self, kXPLastCollectionWidthKey, @(w), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    objc_setAssociatedObject(self, kXPLastPinchDeltaKey, @(curDelta), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    // Defer layout invalidation to next runloop pass so we never re-dirty inside layoutSubviews.
                    __weak UICollectionView *weakCV = self;
                    BOOL useHomeRelayout = isHomeFeedCV;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        UICollectionView *cv = weakCV;
                        if (!cv || !cv.window) return;
                        if (useHomeRelayout) {
                            XPRelayoutHomeCollectionView(cv);
                        } else {
                            [cv.collectionViewLayout invalidateLayout];
                            [cv setNeedsLayout];
                        }
                    });
                }
            }
        }
    }
}

// ---------------------------------------------------------------------------
// 7. Standalone Flutter Style 1: Centered 600pt MaxWidth clamping
// ---------------------------------------------------------------------------
static BOOL XPShouldClampFlutterVC(UIViewController *vc) {
    if (!vc) return NO;
    NSString *clsName = NSStringFromClass([vc class]);
    NSArray<NSString *> *excluded = @[
        @"Home", @"Search", @"Detail", @"LocalCity", @"Overlay",
        @"PCFlutter", @"FY26", @"Splash", @"Reward", @"Ad",
        @"Policy", @"Privacy", @"Launch"
    ];
    for (NSString *kw in excluded) {
        if ([clsName containsString:kw]) return NO;
    }
    SEL viewOpaqueSel = NSSelectorFromString(@"isViewOpaque");
    if ([vc respondsToSelector:viewOpaqueSel]) {
        BOOL isOpaque = ((BOOL (*)(id, SEL))objc_msgSend)(vc, viewOpaqueSel);
        if (!isOpaque) return NO;
    } else if ([vc respondsToSelector:@selector(opaque)]) {
        BOOL isOpaque = ((BOOL (*)(id, SEL))objc_msgSend)(vc, @selector(opaque));
        if (!isOpaque) return NO;
    }
    UIViewController *p = vc.parentViewController;
    while (p) {
        NSString *pCls = NSStringFromClass([p class]);
        if ([pCls isEqualToString:@"FMSplitHostViewController"]) {
            if (p.isViewLoaded && p.view.bounds.size.width >= 860.0) {
                if ([p respondsToSelector:@selector(visiblePanes)]) {
                    NSArray *panes = ((id (*)(id, SEL))objc_msgSend)(p, @selector(visiblePanes));
                    if (panes.count > 1) return NO;
                }
                if (XPHasActiveSplitSecondaryInVC(p)) {
                    return NO;
                }
            }
        } else if ([pCls containsString:@"Parallel"]) {
            if (p.isViewLoaded && p.view.bounds.size.width >= 860.0) {
                return NO;
            }
        }
        p = p.parentViewController;
    }
    return YES;
}

static const void *kXPFlutterClampSupWKey = &kXPFlutterClampSupWKey;
static const void *kXPFlutterClampCountKey = &kXPFlutterClampCountKey;
static _Thread_local BOOL gXPInFlutterClamp = NO;

static void XPUpdateFlutterHairlineBorders(UIView *view, BOOL show) {
    UIView *leftLine = objc_getAssociatedObject(view, kXPLeftBorderKey);
    UIView *rightLine = objc_getAssociatedObject(view, kXPRightBorderKey);
    if (!objc_getAssociatedObject(view, kXPBordersAddedKey)) {
        if (!show) return;
        leftLine = [[UIView alloc] init];
        rightLine = [[UIView alloc] init];
        UIColor *sepColor = [UIColor separatorColor];
        leftLine.backgroundColor = sepColor;
        rightLine.backgroundColor = sepColor;
        leftLine.autoresizingMask = UIViewAutoresizingFlexibleHeight | UIViewAutoresizingFlexibleRightMargin;
        rightLine.autoresizingMask = UIViewAutoresizingFlexibleHeight | UIViewAutoresizingFlexibleLeftMargin;
        [view addSubview:leftLine];
        [view addSubview:rightLine];
        objc_setAssociatedObject(view, kXPLeftBorderKey, leftLine, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, kXPRightBorderKey, rightLine, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, kXPBordersAddedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (leftLine.hidden != !show) leftLine.hidden = !show;
    if (rightLine.hidden != !show) rightLine.hidden = !show;
    if (show) {
        CGFloat px = 1.0 / MAX(1.0, view.window ? view.window.screen.scale : 2.0);
        CGRect lf = CGRectMake(0.0, 0.0, px, view.bounds.size.height);
        CGRect rf = CGRectMake(view.bounds.size.width - px, 0.0, px, view.bounds.size.height);
        if (!CGRectEqualToRect(leftLine.frame, lf)) leftLine.frame = lf;
        if (!CGRectEqualToRect(rightLine.frame, rf)) rightLine.frame = rf;
        if (view.subviews.lastObject != rightLine) {
            [view bringSubviewToFront:leftLine];
            [view bringSubviewToFront:rightLine];
        }
    }
}

static void XPApplyFlutterCenteredClamp(UIViewController *vc) {
    if (gXPInFlutterClamp || !vc.isViewLoaded || !vc.view.window || !vc.view.superview) return;
    if (XPIsPrivacyShowingNow()) return;

    CGRect supBounds = vc.view.superview.bounds;
    if (supBounds.size.width < 100.0 || supBounds.size.height < 100.0) return;

    // Guard against parent layout fighting vc.view.frame in the same width state
    NSNumber *lastSupW = objc_getAssociatedObject(vc, kXPFlutterClampSupWKey);
    NSNumber *cntNum = objc_getAssociatedObject(vc, kXPFlutterClampCountKey);
    NSInteger cnt = (lastSupW && fabs(lastSupW.doubleValue - supBounds.size.width) <= 1.0) ? (cntNum.integerValue + 1) : 1;
    objc_setAssociatedObject(vc, kXPFlutterClampSupWKey, @(supBounds.size.width), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(vc, kXPFlutterClampCountKey, @(cnt), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (cnt > 6) return;

    gXPInFlutterClamp = YES;
    if (XPIsPadDevice() && XPShouldClampFlutterVC(vc) && supBounds.size.width > 640.0) {
        CGFloat targetW = 600.0;
        CGFloat x = floor((supBounds.size.width - targetW) * 0.5);
        CGRect targetFrame = CGRectMake(x, 0.0, targetW, supBounds.size.height);
        vc.view.autoresizingMask = UIViewAutoresizingFlexibleHeight | UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
        if (!CGRectEqualToRect(vc.view.frame, targetFrame)) {
            vc.view.frame = targetFrame;
        }
        vc.view.superview.backgroundColor = [UIColor systemGroupedBackgroundColor];
        if (vc.navigationController && vc.navigationController.view) {
            vc.navigationController.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
        }
        XPUpdateFlutterHairlineBorders(vc.view, YES);
    } else {
        BOOL wasClamped = [objc_getAssociatedObject(vc.view, kXPBordersAddedKey) boolValue];
        if (fabs(vc.view.frame.size.width - supBounds.size.width) > 1.0 &&
            (XPShouldClampFlutterVC(vc) || wasClamped)) {
            vc.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            vc.view.frame = supBounds;
        }
        XPUpdateFlutterHairlineBorders(vc.view, NO);
    }
    gXPInFlutterClamp = NO;
}

static IMP orig_FlutterVC_viewDidLayout = NULL;
static void hook_FlutterVC_viewDidLayout(UIViewController *self, SEL _cmd) {
    XPApplyFlutterCenteredClamp(self);
    ((void (*)(id, SEL))orig_FlutterVC_viewDidLayout)(self, _cmd);
}

// ---------------------------------------------------------------------------
// 8. "我的" Centered iPad Card Flow (~760pt Top Cards + Full-Width Waterfall)
// ---------------------------------------------------------------------------
BOOL XPIsAccountSPNContainerView(id view) {
    if (![view isKindOfClass:[UIView class]]) return NO;
    UIView *v = (UIView *)view;
    for (int i = 0; i < 10 && v; i++) {
        NSString *clsName = NSStringFromClass([v class]);
        if ([clsName containsString:@"XAccountView"]) {
            return YES;
        }
        v = v.superview;
    }
    UIResponder *r = ((UIView *)view).nextResponder;
    for (int i = 0; i < 8 && r; i++) {
        NSString *clsName = NSStringFromClass([r class]);
        if ([clsName containsString:@"XAccountViewController"]) {
            return YES;
        }
        r = r.nextResponder;
    }
    return NO;
}

UIEdgeInsets XPAdjustedAccountSPNInset(id container, UICollectionView *cv, NSInteger section, UIEdgeInsets origInset) {
    (void)container;
    if (!XPIsPadDevice()) return origInset;
    CGFloat containerW = (cv && cv.bounds.size.width > 100.0) ? cv.bounds.size.width : XPActiveWindowSize().width;
    XPApplyAccountCollectionBackground(cv, containerW > 820.0);
    if (section != 0 || containerW <= 820.0) {
        return origInset;
    }
    CGFloat targetW = XPAccountCenteredCardWidth(containerW);
    CGFloat side = floor((containerW - targetW) * 0.5);
    if (side < 24.0) side = 24.0;
    return UIEdgeInsetsMake(origInset.top, side, MAX(origInset.bottom, 12.0), side);
}

CGSize XPAdjustedAccountSPNItemSize(id container, UICollectionView *cv, NSIndexPath *ip, CGSize origSize) {
    (void)container;
    if (!XPIsPadDevice() || !ip || ip.section != 0 || origSize.width <= 0.0 || origSize.height <= 0.0) {
        return origSize;
    }
    CGFloat containerW = (cv && cv.bounds.size.width > 100.0) ? cv.bounds.size.width : XPActiveWindowSize().width;
    if (containerW <= 820.0) {
        return origSize;
    }
    CGFloat targetW = XPAccountCenteredCardWidth(containerW);
    CGFloat side = floor((containerW - targetW) * 0.5);
    if (side < 24.0) side = 24.0;
    CGFloat itemW = MAX(200.0, containerW - 2.0 * side);
    return CGSizeMake(itemW, origSize.height);
}

static BOOL XPViewIsTopUserInfoCell(UIView *view, int depth) {
    if (!view || depth > 4) return NO;
    NSString *clsName = NSStringFromClass([view class]);
    if ([clsName containsString:@"TopUserInfo"] || [clsName containsString:@"UserAvatar"]) {
        return YES;
    }
    for (UIView *sub in view.subviews) {
        if (XPViewIsTopUserInfoCell(sub, depth + 1)) {
            return YES;
        }
    }
    return NO;
}

void XPStyleAccountSPNCell(id container, UICollectionView *cv, UICollectionViewCell *cell, NSIndexPath *ip) {
    (void)container;
    if (!cell) return;
    CGFloat containerW = (cv && cv.bounds.size.width > 100.0) ? cv.bounds.size.width : XPActiveWindowSize().width;
    if (XPIsPadDevice() && ip && ip.section == 0 && containerW > 820.0) {
        XPApplyAccountCollectionBackground(cv, YES);
        objc_setAssociatedObject(cell, kXPAccountStyledCellKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        BOOL isTopInfo = [cell.reuseIdentifier containsString:@"TopUserInfo"] ||
                         [cell.reuseIdentifier containsString:@"UserAvatar"] ||
                         XPViewIsTopUserInfoCell(cell.contentView, 0);
        cell.layer.cornerRadius = 16.0;
        cell.contentView.layer.cornerRadius = 16.0;
        // Do NOT clip TopUserInfo cell so the right-side "官方客服 / 设置" buttons remain 100% hittable
        cell.clipsToBounds = !isTopInfo;
        cell.contentView.clipsToBounds = !isTopInfo;
        if (isTopInfo) {
            cell.userInteractionEnabled = YES;
            cell.contentView.userInteractionEnabled = YES;
            if (@available(iOS 13.0, *)) {
                cell.backgroundColor = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
                    return tc.userInterfaceStyle == UIUserInterfaceStyleDark
                        ? [UIColor secondarySystemGroupedBackgroundColor]
                        : [UIColor whiteColor];
                }];
            } else {
                cell.backgroundColor = [UIColor whiteColor];
            }
        } else {
            cell.backgroundColor = [UIColor clearColor];
        }
    } else if ([objc_getAssociatedObject(cell, kXPAccountStyledCellKey) boolValue]) {
        objc_setAssociatedObject(cell, kXPAccountStyledCellKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        cell.layer.cornerRadius = 0.0;
        cell.clipsToBounds = NO;
        cell.backgroundColor = nil;
        cell.contentView.layer.cornerRadius = 0.0;
        cell.contentView.clipsToBounds = NO;
    }
}

static BOOL XPIsAccountPrimaryDXEngine(id engine) {
    if (!engine) return NO;
    NSNumber *cached = objc_getAssociatedObject(engine, kXPAccountDXFlagKey);
    if (cached) return cached.boolValue;

    NSString *biz = nil;
    SEL bizSel = NSSelectorFromString(@"bizType");
    SEL cfgSel = NSSelectorFromString(@"config");
    if ([engine respondsToSelector:bizSel]) {
        id val = ((id (*)(id, SEL))objc_msgSend)(engine, bizSel);
        if ([val isKindOfClass:[NSString class]]) biz = (NSString *)val;
    }
    if (!biz && [engine respondsToSelector:cfgSel]) {
        id cfg = ((id (*)(id, SEL))objc_msgSend)(engine, cfgSel);
        if (cfg && [cfg respondsToSelector:bizSel]) {
            id val = ((id (*)(id, SEL))objc_msgSend)(cfg, bizSel);
            if ([val isKindOfClass:[NSString class]]) biz = (NSString *)val;
        }
    }
    BOOL isAcct = [biz isEqualToString:@"xAccount"];
    if (biz.length > 0) {
        objc_setAssociatedObject(engine, kXPAccountDXFlagKey, @(isAcct), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return isAcct;
}

static int XPClampAccountWidthSpec(id engine, int widthSpec) {
    if (!XPIsPadDevice() || !XPIsAccountPrimaryDXEngine(engine)) return widthSpec;
    uint32_t u = (uint32_t)widthSpec;
    uint32_t mode = u & 0xC0000000u;
    uint32_t val  = u & 0x3FFFFFFFu;
    if (val == 0) return widthSpec;

    CGFloat activeW = XPActiveWindowSize().width;
    if (activeW <= 820.0) return widthSpec;

    CGFloat targetW = XPAccountCenteredCardWidth(activeW);
    CGFloat mul = 1.0;
    if ((CGFloat)val > activeW * 2.4) {
        mul = 3.0;
    } else if ((CGFloat)val > activeW * 1.45) {
        mul = 2.0;
    }
    uint32_t maxVal = (uint32_t)lround(targetW * mul);
    if (val > maxVal) {
        return (int)(mode | (maxVal & 0x3FFFFFFFu));
    }
    return widthSpec;
}

// Ensure XAccountSideNavigationView never swallows taps meant for top-right "官方客服 / 设置" buttons
static IMP orig_XAccountSideNav_pointInside = NULL;
static BOOL hook_XAccountSideNav_pointInside(UIView *self, SEL _cmd, CGPoint pt, UIEvent *event) {
    if (XPIsPadDevice()) {
        for (UIView *sub in self.subviews) {
            if (sub.hidden || sub.alpha < 0.05 || !sub.userInteractionEnabled) continue;
            CGPoint subPt = [self convertPoint:pt toView:sub];
            if ([sub pointInside:subPt withEvent:event]) {
                return YES;
            }
        }
        return NO;
    }
    return orig_XAccountSideNav_pointInside
        ? ((BOOL (*)(id, SEL, CGPoint, id))orig_XAccountSideNav_pointInside)(self, _cmd, pt, event)
        : NO;
}

static IMP orig_DXEngine_initWithConfig = NULL;
static id hook_DXEngine_initWithConfig(id self, SEL _cmd, id config) {
    id engine = ((id (*)(id, SEL, id))orig_DXEngine_initWithConfig)(self, _cmd, config);
    SEL bizSel = NSSelectorFromString(@"bizType");
    if (engine && config && [config respondsToSelector:bizSel]) {
        id val = ((id (*)(id, SEL))objc_msgSend)(config, bizSel);
        if ([val isKindOfClass:[NSString class]]) {
            BOOL isAcct = [(NSString *)val isEqualToString:@"xAccount"];
            objc_setAssociatedObject(engine, kXPAccountDXFlagKey, @(isAcct), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    return engine;
}

static IMP orig_DXEngine_setScreenSize = NULL;
static void hook_DXEngine_setScreenSize(id self, SEL _cmd, CGSize size) {
    if (XPIsPadDevice() && XPIsAccountPrimaryDXEngine(self) && size.width > 820.0) {
        size.width = XPAccountCenteredCardWidth(size.width);
    }
    ((void (*)(id, SEL, CGSize))orig_DXEngine_setScreenSize)(self, _cmd, size);
}

static IMP orig_DXEngine_screenSize = NULL;
static CGSize hook_DXEngine_screenSize(id self, SEL _cmd) {
    CGSize s = ((CGSize (*)(id, SEL))orig_DXEngine_screenSize)(self, _cmd);
    if (XPIsPadDevice() && XPIsAccountPrimaryDXEngine(self) && s.width > 820.0) {
        s.width = XPAccountCenteredCardWidth(s.width);
    }
    return s;
}

static IMP orig_DXEngine_screenRatio = NULL;
static CGFloat hook_DXEngine_screenRatio(id self, SEL _cmd) {
    CGFloat r = ((CGFloat (*)(id, SEL))orig_DXEngine_screenRatio)(self, _cmd);
    if (XPIsPadDevice() && XPIsAccountPrimaryDXEngine(self) && r > (820.0 / 375.0)) {
        CGFloat approxW = r * 375.0;
        return XPAccountCenteredCardWidth(approxW) / 375.0;
    }
    return r;
}

static IMP orig_DXEngine_sizeForTpl = NULL;
static CGSize hook_DXEngine_sizeForTpl(id self, SEL _cmd, id tpl, id data, int widthSpec, int heightSpec, id ctx, id ip, id opts) {
    int clamped = XPClampAccountWidthSpec(self, widthSpec);
    return ((CGSize (*)(id, SEL, id, id, int, int, id, id, id))orig_DXEngine_sizeForTpl)(self, _cmd, tpl, data, clamped, heightSpec, ctx, ip, opts);
}

static IMP orig_DXEngine_renderTpl = NULL;
static UIView *hook_DXEngine_renderTpl(id self, SEL _cmd, id tpl, id data, UIView *rootView, int widthSpec, int heightSpec, id ctx, id ip, id opts) {
    int clamped = XPClampAccountWidthSpec(self, widthSpec);
    return ((UIView *(*)(id, SEL, id, id, id, int, int, id, id, id))orig_DXEngine_renderTpl)(self, _cmd, tpl, data, rootView, clamped, heightSpec, ctx, ip, opts);
}

static IMP orig_DXEngine_prefetchTpl = NULL;
static void hook_DXEngine_prefetchTpl(id self, SEL _cmd, id tpl, id data, int widthSpec, int heightSpec, id ctx, id ip) {
    int clamped = XPClampAccountWidthSpec(self, widthSpec);
    ((void (*)(id, SEL, id, id, int, int, id, id))orig_DXEngine_prefetchTpl)(self, _cmd, tpl, data, clamped, heightSpec, ctx, ip);
}

// ---------------------------------------------------------------------------
// Hook Installer
// ---------------------------------------------------------------------------
void XPInstallStageManagerLayoutHooks(void) {
    NSInteger savedPadDelta = [[NSUserDefaults standardUserDefaults] integerForKey:kXPHomeColumnDeltaKey];
    if (savedPadDelta >= -4 && savedPadDelta <= 4) {
        gXPHomeColumnDeltaPad = savedPadDelta;
    }
    NSInteger savedPhoneDelta = [[NSUserDefaults standardUserDefaults] integerForKey:kXPPhoneHomeColumnDeltaKey];
    if (savedPhoneDelta >= -1 && savedPhoneDelta <= 1) {
        gXPHomeColumnDeltaPhone = savedPhoneDelta;
    }
    double savedSplitFrac = [[NSUserDefaults standardUserDefaults] doubleForKey:kXPSplitPrimaryFractionKey];
    if (savedSplitFrac >= 0.18 && savedSplitFrac <= 0.88) {
        gXPCustomSplitFraction = savedSplitFrac;
    }

    // 1. Contextual UIScreen bounds
    XPHookInstance([UIScreen class], @selector(bounds), (IMP)hook_UIScreen_bounds, &orig_UIScreen_bounds);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wundeclared-selector"
    XPHookInstance([UIScreen class], @selector(applicationFrame), (IMP)hook_UIScreen_appFrame, &orig_UIScreen_appFrame);
    XPHookClass([UIScreen class], NSSelectorFromString(@"isScreenAdapterDisable"), (IMP)hook_UIScreen_isScreenAdapterDisable, &orig_UIScreen_isScreenAdapterDisable);
    XPHookClass([UIScreen class], NSSelectorFromString(@"fm_doubleFeedColumns"), (IMP)hook_UIScreen_doubleFeedColumns, &orig_UIScreen_doubleFeedColumns);
    XPHookClass([UIScreen class], NSSelectorFromString(@"fm_doubleFeedColumnsForWidth:"), (IMP)hook_UIScreen_doubleFeedColumnsForWidth, &orig_UIScreen_doubleFeedColumnsForWidth);
#pragma clang diagnostic pop

    // 2. FMAppDelegate (launch breadcrumbs) + FMSceneDelegate
    Class fmAppDel = objc_getClass("FMAppDelegate");
    XPHookInstance(fmAppDel, @selector(application:didFinishLaunchingWithOptions:), (IMP)hook_FMAppDelegate_didFinish, &orig_FMAppDelegate_didFinish);
    XPHookInstance(fmAppDel, NSSelectorFromString(@"fmSafeModeApplication:didFinishLaunchingWithOptions:"), (IMP)hook_FMAppDelegate_safeDidFinish, &orig_FMAppDelegate_safeDidFinish);
    XPHookInstance(fmAppDel, NSSelectorFromString(@"dealSafeModelWithAPPlication:didFinishLaunchingWithOptions:"), (IMP)hook_FMAppDelegate_dealSafe, &orig_FMAppDelegate_dealSafe);

    Class fmSceneCls = objc_getClass("FMSceneDelegate");
    XPHookInstance(fmSceneCls, @selector(scene:willConnectToSession:options:), (IMP)hook_FMSceneDelegate_willConnect, &orig_FMSceneDelegate_willConnect);
    XPHookInstance(fmSceneCls, @selector(windowScene:didUpdateCoordinateSpace:interfaceOrientation:traitCollection:), (IMP)hook_FMSceneDelegate_didUpdateCoord, &orig_FMSceneDelegate_didUpdateCoord);
    if (@available(iOS 16.0, *)) {
        XPHookInstance(fmSceneCls, @selector(windowScene:didUpdateEffectiveGeometry:), (IMP)hook_FMSceneDelegate_didUpdateGeom, &orig_FMSceneDelegate_didUpdateGeom);
    }
    XPHookInstance(fmSceneCls, @selector(supportedInterfaceOrientationsForWindowScene:), (IMP)hook_FMSceneDelegate_orientations, &orig_FMSceneDelegate_orientations);

    // 3. FMViewUtils + FMiOSVersion + FMRootViewController
    Class fmIOSVer = objc_getClass("FMiOSVersion");
    XPHookClass(fmIOSVer, NSSelectorFromString(@"is_iPAD"), (IMP)hook_FMiOSVersion_isIPad, &orig_FMiOSVersion_isIPad);

    Class fmViewUtils = objc_getClass("FMViewUtils");
    XPHookClass(fmViewUtils, NSSelectorFromString(@"isFoldableDevice"), (IMP)hook_FMViewUtils_isFoldable, &orig_FMViewUtils_isFoldable);
    XPHookClass(fmViewUtils, NSSelectorFromString(@"foldPostureForView:"), (IMP)hook_FMViewUtils_foldPosture, &orig_FMViewUtils_foldPosture);

    Class fmRoot = objc_getClass("FMRootViewController");
    XPHookInstance(fmRoot, @selector(init), (IMP)hook_FMRoot_init, &orig_FMRoot_init);
    XPHookInstance(fmRoot, @selector(loadView), (IMP)hook_FMRoot_loadView, &orig_FMRoot_loadView);
    XPHookInstance(fmRoot, @selector(viewWillLayoutSubviews), (IMP)hook_FMRoot_viewWillLayout, &orig_FMRoot_viewWillLayout);
    XPHookInstance(fmRoot, @selector(viewDidAppear:), (IMP)hook_FMRoot_viewDidAppear, &orig_FMRoot_viewDidAppear);
    XPHookInstance(fmRoot, NSSelectorFromString(@"usesAdaptiveTabLayout"), (IMP)hook_FMRoot_usesAdaptiveTabLayout, &orig_FMRoot_usesAdaptiveTabLayout);
    XPHookInstance(fmRoot, NSSelectorFromString(@"loadTabBarViewControllers"), (IMP)hook_FMRoot_loadTabs, &orig_FMRoot_loadTabs);
    XPHookInstance(fmRoot, @selector(viewWillTransitionToSize:withTransitionCoordinator:), (IMP)hook_FMRoot_willTransition, &orig_FMRoot_willTransition);

    // 4. FMSplitHostViewController & FMSplitRouteRule
    Class fmSplit = objc_getClass("FMSplitHostViewController");
    if (@available(iOS 17.0, *)) {
        // iOS 17+ uses UITraitOverrides in XPUpdateHorizontalSizeClassForVC.
    } else if (XPIsPadDevice()) {
        XPHookInstance(fmRoot, @selector(traitCollection), (IMP)hook_FMRoot_traitCollection, &orig_FMRoot_traitCollection);
        XPHookInstance(fmSplit, @selector(traitCollection), (IMP)hook_FMSplit_traitCollection, &orig_FMSplit_traitCollection);
    }
    XPHookInstance(fmSplit, NSSelectorFromString(@"resolvePrimaryFrame:secondaryFrame:"), (IMP)hook_FMSplit_resolvePrimarySecondary, &orig_FMSplit_resolvePrimarySecondary);
    XPHookInstance(fmSplit, NSSelectorFromString(@"performPaneLayout"), (IMP)hook_FMSplit_performPaneLayout, &orig_FMSplit_performPaneLayout);
    XPHookInstance(fmSplit, @selector(viewDidLayoutSubviews), (IMP)hook_FMSplit_viewDidLayout, &orig_FMSplit_viewDidLayout);
    XPHookInstance(fmSplit, NSSelectorFromString(@"preferredPrimaryWidthFraction"), (IMP)hook_FMSplit_preferredFraction, &orig_FMSplit_preferredFraction);
    XPHookInstance(fmSplit, NSSelectorFromString(@"minimumPrimaryWidth"), (IMP)hook_FMSplit_minPrimaryWidth, &orig_FMSplit_minPrimaryWidth);
    XPHookInstance(fmSplit, NSSelectorFromString(@"configurePrimaryWidthFraction:showsTargetWhenSinglePage:reservesTargetHeaderTopInset:"), (IMP)hook_FMSplit_configureFraction, &orig_FMSplit_configureFraction);
    XPHookInstance(fmSplit, @selector(supportedInterfaceOrientations), (IMP)hook_FMSplit_orientations, &orig_FMSplit_orientations);
    XPHookInstance(fmRoot, NSSelectorFromString(@"tabBar:didSelectAtIndex:"), (IMP)hook_FMRoot_tabBarDidSelect, &orig_FMRoot_tabBarDidSelect);

    Class fmSplitEnv = objc_getClass("FMSplitEnvironment");
    XPHookClass(fmSplitEnv, NSSelectorFromString(@"allowsSplitForView:"), (IMP)hook_FMSplitEnv_allowsSplit, &orig_FMSplitEnv_allowsSplit);
    XPHookClass(fmSplitEnv, NSSelectorFromString(@"resolveFramesForView:primaryWidthFraction:minimumPrimaryWidth:minimumSecondaryWidth:primaryFrame:secondaryFrame:"), (IMP)hook_FMSplitEnv_resolveFrames, &orig_FMSplitEnv_resolveFrames);

    Class fmSplitRouter = objc_getClass("FMSplitRouter");
    XPHookClass(fmSplitRouter, NSSelectorFromString(@"tryPushViewController:fromNavigationController:routeURL:routeQuery:animated:"), (IMP)hook_FMSplitRouter_tryPush, &orig_FMSplitRouter_tryPush);
    XPHookClass(fmSplitRouter, NSSelectorFromString(@"ruleForSource:targetURL:"), (IMP)hook_FMSplitRouter_ruleForSource, &orig_FMSplitRouter_ruleForSource);

    Class fmSplitRule = objc_getClass("FMSplitRouteRule");
    XPHookInstance(fmSplitRule, NSSelectorFromString(@"preferredPrimaryWidthFraction"), (IMP)hook_FMSplitRule_preferredFraction, &orig_FMSplitRule_preferredFraction);
    XPHookInstance(fmSplitRule, NSSelectorFromString(@"setPreferredPrimaryWidthFraction:"), (IMP)hook_FMSplitRule_setPreferredFraction, &orig_FMSplitRule_setPreferredFraction);

    Class parallelVC = objc_getClass("ParallelViewController");
    XPHookInstance(parallelVC, NSSelectorFromString(@"halfWidth"), (IMP)hook_Parallel_halfWidth, &orig_Parallel_halfWidth);
    XPHookInstance(parallelVC, NSSelectorFromString(@"rightViewFrame"), (IMP)hook_Parallel_rightViewFrame, &orig_Parallel_rightViewFrame);

    // 4b. Item Detail Duplicate Back Arrow Fix
    Class xDetailVC = objc_getClass("XDetailViewController");
    XPHookInstance(xDetailVC, @selector(viewDidLayoutSubviews), (IMP)hook_XDetailVC_viewDidLayout, &orig_XDetailVC_viewDidLayout);
    Class xDetailAdaptiveVC = objc_getClass("XDetailAdaptiveViewController");
    XPHookInstance(xDetailAdaptiveVC, @selector(viewDidLayoutSubviews), (IMP)hook_XDetailAdaptiveVC_viewDidLayout, &orig_XDetailAdaptiveVC_viewDidLayout);
    Class xDetailSideNav = objc_getClass("_TtC7XDetail25XDetailSideNavigationView");
    XPHookInstance(xDetailSideNav, @selector(layoutSubviews), (IMP)hook_XDetailSideNav_layoutSubviews, &orig_XDetailSideNav_layoutSubviews);
    Class xDetailAppBar = objc_getClass("_TtC7XDetail17AppBarContentView");
    XPHookInstance(xDetailAppBar, @selector(layoutSubviews), (IMP)hook_XDetailAppBar_layoutSubviews, &orig_XDetailAppBar_layoutSubviews);
    Class xDetailGradAppBar = objc_getClass("_TtC7XDetail25GradientAppBarContentView");
    XPHookInstance(xDetailGradAppBar, @selector(layoutSubviews), (IMP)hook_XDetailGradAppBar_layoutSubviews, &orig_XDetailGradAppBar_layoutSubviews);
    Class fmDrawer = objc_getClass("FMDrawerPresentationView");
    XPHookInstance(fmDrawer, NSSelectorFromString(@"updateFoldableBackButton"), (IMP)hook_FMDrawer_updateBackBtn, &orig_FMDrawer_updateBackBtn);
    XPHookInstance(fmDrawer, @selector(layoutSubviews), (IMP)hook_FMDrawer_layoutSubviews, &orig_FMDrawer_layoutSubviews);

    Class xAccountSideNav = objc_getClass("_TtC8IFMatrix26XAccountSideNavigationView");
    XPHookInstance(xAccountSideNav, @selector(pointInside:withEvent:), (IMP)hook_XAccountSideNav_pointInside, &orig_XAccountSideNav_pointInside);

    // 5. Window Metric Providers
    Class tbPadCfg = objc_getClass("TBIPadConfig");
    XPHookInstance(tbPadCfg, NSSelectorFromString(@"windowSize"), (IMP)hook_TBIPadConfig_windowSize, &orig_TBIPadConfig_windowSize);
    XPHookInstance(tbPadCfg, NSSelectorFromString(@"deviceSize"), (IMP)hook_TBIPadConfig_windowSize, &orig_TBIPadConfig_deviceSize);
    XPHookInstance(tbPadCfg, NSSelectorFromString(@"isIPad"), (IMP)hook_TBIPadConfig_isIPad, &orig_TBIPadConfig_isIPad);
    XPHookInstance(tbPadCfg, NSSelectorFromString(@"isPortrait"), (IMP)hook_TBIPadConfig_isPortrait, &orig_TBIPadConfig_isPortrait);
    XPHookInstance(tbPadCfg, NSSelectorFromString(@"sizeClass"), (IMP)hook_TBIPadConfig_sizeClass, &orig_TBIPadConfig_sizeClass);
    XPHookInstance(tbPadCfg, NSSelectorFromString(@"sizeType"), (IMP)hook_TBIPadConfig_sizeType, &orig_TBIPadConfig_sizeType);

    Class tbPadAdapt = objc_getClass("TBIPadAdaptiveConfig");
    XPHookClass(tbPadAdapt, NSSelectorFromString(@"windowSize"), (IMP)hook_TBIPadAdaptive_windowSize, &orig_TBIPadAdaptive_windowSize);
    XPHookClass(tbPadAdapt, NSSelectorFromString(@"deviceSize"), (IMP)hook_TBIPadAdaptive_windowSize, &orig_TBIPadAdaptive_deviceSize);
    XPHookClass(tbPadAdapt, NSSelectorFromString(@"isIPad"), (IMP)hook_TBIPadAdaptive_isIPad, &orig_TBIPadAdaptive_isIPad);
    XPHookClass(tbPadAdapt, NSSelectorFromString(@"isPortrait"), (IMP)hook_TBIPadAdaptive_isPortrait, &orig_TBIPadAdaptive_isPortrait);
    XPHookClass(tbPadAdapt, NSSelectorFromString(@"sizeClass"), (IMP)hook_TBIPadAdaptive_sizeClass, &orig_TBIPadAdaptive_sizeClass);
    XPHookClass(tbPadAdapt, NSSelectorFromString(@"sizeType"), (IMP)hook_TBIPadAdaptive_sizeType, &orig_TBIPadAdaptive_sizeType);

    Class fmDXPad = objc_getClass("FMDXIPadInterfaceIMP");
    XPHookClass(fmDXPad, NSSelectorFromString(@"windowSize"), (IMP)hook_FMDXIPad_windowSize, &orig_FMDXIPad_windowSize);
    XPHookClass(fmDXPad, NSSelectorFromString(@"isIPad"), (IMP)hook_FMDXIPad_isIPad, &orig_FMDXIPad_isIPad);
    XPHookClass(fmDXPad, NSSelectorFromString(@"isPortrait"), (IMP)hook_FMDXIPad_isPortrait, &orig_FMDXIPad_isPortrait);
    XPHookClass(fmDXPad, NSSelectorFromString(@"sizeClass"), (IMP)hook_FMDXIPad_sizeClass, &orig_FMDXIPad_sizeClass);
    XPHookClass(fmDXPad, NSSelectorFromString(@"sizeType"), (IMP)hook_FMDXIPad_sizeType, &orig_FMDXIPad_sizeType);

    Class aliUI = objc_getClass("AliUIAdaptiveConfig");
    XPHookInstance(aliUI, NSSelectorFromString(@"screenWidth"), (IMP)hook_AliUI_screenWidth, &orig_AliUI_screenWidth);
    XPHookInstance(aliUI, NSSelectorFromString(@"screenHeight"), (IMP)hook_AliUI_screenHeight, &orig_AliUI_screenHeight);
    XPHookInstance(aliUI, NSSelectorFromString(@"maxHorizontalViewWidth"), (IMP)hook_AliUI_maxHorizWidth, &orig_AliUI_maxHorizWidth);
    XPHookInstance(aliUI, NSSelectorFromString(@"isIpad"), (IMP)hook_AliUI_isIpad, &orig_AliUI_isIpad);
    XPHookInstance(aliUI, NSSelectorFromString(@"enableLandscape"), (IMP)hook_AliUI_enableLandscape, &orig_AliUI_enableLandscape);
    XPHookInstance(aliUI, NSSelectorFromString(@"enableAutoLayoutUI"), (IMP)hook_AliUI_enableAutoLayout, &orig_AliUI_enableAutoLayout);

    Class dxGlobal = objc_getClass("DXGlobalConfig");
    XPHookClass(dxGlobal, NSSelectorFromString(@"isPadMode"), (IMP)hook_DXGlobal_isPadMode, &orig_DXGlobal_isPadMode);

    Class tbdGlobal = objc_getClass("TBDGlobalConfig");
    XPHookClass(tbdGlobal, NSSelectorFromString(@"isPadMode"), (IMP)hook_TBDGlobal_isPadMode, &orig_TBDGlobal_isPadMode);
    XPHookInstance(tbdGlobal, NSSelectorFromString(@"screenWidthOfUuid:"), (IMP)hook_TBDGlobal_screenWidth, &orig_TBDGlobal_screenWidth);
    XPHookInstance(tbdGlobal, NSSelectorFromString(@"screenHeightOfUuid:"), (IMP)hook_TBDGlobal_screenHeight, &orig_TBDGlobal_screenHeight);

    // 6. Multi-column Waterfalls
    Class homeLayoutCfg = objc_getClass("_TtC8IFMatrix23HomeTabPageLayoutConfig");
    XPHookClass(homeLayoutCfg, NSSelectorFromString(@"columnCountForWidth:"), (IMP)hook_HomeLayoutCfg_colForWidth, &orig_HomeLayoutCfg_colForWidth);
    XPHookClass(homeLayoutCfg, NSSelectorFromString(@"columnCount"), (IMP)hook_HomeLayoutCfg_col, &orig_HomeLayoutCfg_col);
    XPHookClass(homeLayoutCfg, NSSelectorFromString(@"dxGetFeedsCardWidthWithEngine:"), (IMP)hook_HomeLayoutCfg_dxCardWidth, &orig_HomeLayoutCfg_dxCardWidth);
    XPHookClass(homeLayoutCfg, NSSelectorFromString(@"dxGetNewFeedsCardWidthWithEngine:"), (IMP)hook_HomeLayoutCfg_dxNewCardWidth, &orig_HomeLayoutCfg_dxNewCardWidth);

    Class fy26Inner = objc_getClass("_TtC8IFMatrix28FY26HomeInnerPageViewAdapter");
    XPHookInstance(fy26Inner, NSSelectorFromString(@"columnCountForContainerWidth:"), (IMP)hook_FY26Inner_colCountForWidth, &orig_FY26Inner_colCountForWidth);
    XPHookInstance(fy26Inner, NSSelectorFromString(@"dxCardWidthForTemplateData:"), (IMP)hook_FY26Inner_dxCardWidth, &orig_FY26Inner_dxCardWidth);

    Class fmHomeLayout = objc_getClass("FMHomeTabPageLayout");
    XPHookInstance(fmHomeLayout, @selector(prepareLayout), (IMP)hook_FMHomeLayout_prepare, &orig_FMHomeLayout_prepare);

    Class dxWaterfall = objc_getClass("DXWaterfallCollectionViewLayout");
    XPHookInstance(dxWaterfall, @selector(prepareLayout), (IMP)hook_DXWaterfall_prepare, &orig_DXWaterfall_prepare);
    XPHookInstance(dxWaterfall, @selector(shouldInvalidateLayoutForBoundsChange:), (IMP)hook_DXWaterfall_shouldInvalidate, &orig_DXWaterfall_shouldInvalidate);

    Class ncWaterfall = objc_getClass("NCWaterfallFlowLayout");
    XPHookInstance(ncWaterfall, NSSelectorFromString(@"numberOfColumns"), (IMP)hook_NCWaterfall_numCols, &orig_NCWaterfall_numCols);
    XPHookInstance(ncWaterfall, @selector(shouldInvalidateLayoutForBoundsChange:), (IMP)hook_NCWaterfall_shouldInvalidate, &orig_NCWaterfall_shouldInvalidate);

    Class xsWaterfall = objc_getClass("XSearchWaterfallLayout");
    XPHookInstance(xsWaterfall, @selector(prepareLayout), (IMP)hook_XSWaterfall_prepare, &orig_XSWaterfall_prepare);
    XPHookInstance(xsWaterfall, @selector(columnCountForSection:), (IMP)hook_XSWaterfall_colForSection, &orig_XSWaterfall_colForSection);
    XPHookInstance(xsWaterfall, @selector(shouldInvalidateLayoutForBoundsChange:), (IMP)hook_XSWaterfall_shouldInvalidate, &orig_XSWaterfall_shouldInvalidate);

    Class mainSearchVC = objc_getClass("_TtC12XSearchSwift29MainSearchFeedsViewController");
    XPHookInstance(mainSearchVC, NSSelectorFromString(@"collectionView:layout:columnCountForSection:"), (IMP)hook_MainSearch_colCount, &orig_MainSearch_colCount);

    XPHookInstance([UICollectionView class], @selector(layoutSubviews), (IMP)hook_UICollectionView_layoutSubviews, &orig_UICollectionView_layoutSubviews);

    // 7. Standalone Flutter Style 1 (600pt centered clamping)
    Class flutterVC = objc_getClass("FlutterViewController");
    XPHookInstance(flutterVC, @selector(viewDidLayoutSubviews), (IMP)hook_FlutterVC_viewDidLayout, &orig_FlutterVC_viewDidLayout);

    // 8. "我的" Centered 760pt iPad Card Flow via DinamicXEngine (xAccount only)
    Class dxEngine = objc_getClass("DinamicXEngine");
    XPHookInstance(dxEngine, NSSelectorFromString(@"initWithConfig:"), (IMP)hook_DXEngine_initWithConfig, &orig_DXEngine_initWithConfig);
    XPHookInstance(dxEngine, NSSelectorFromString(@"setScreenSize:"), (IMP)hook_DXEngine_setScreenSize, &orig_DXEngine_setScreenSize);
    XPHookInstance(dxEngine, NSSelectorFromString(@"screenSize"), (IMP)hook_DXEngine_screenSize, &orig_DXEngine_screenSize);
    XPHookInstance(dxEngine, NSSelectorFromString(@"screenRatio"), (IMP)hook_DXEngine_screenRatio, &orig_DXEngine_screenRatio);
    XPHookInstance(dxEngine, NSSelectorFromString(@"_sizeForTemplate:data:widthSpec:heightSpec:context:indexPath:options:"), (IMP)hook_DXEngine_sizeForTpl, &orig_DXEngine_sizeForTpl);
    XPHookInstance(dxEngine, NSSelectorFromString(@"_renderTemplate:data:inRootView:widthSpec:heightSpec:context:indexPath:options:"), (IMP)hook_DXEngine_renderTpl, &orig_DXEngine_renderTpl);
    XPHookInstance(dxEngine, NSSelectorFromString(@"prefetchTemplate:data:widthSpec:heightSpec:context:indexPath:"), (IMP)hook_DXEngine_prefetchTpl, &orig_DXEngine_prefetchTpl);

    XPLog(@"Stage Manager layout hooks installed.");
}
