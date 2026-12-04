#import "XianyuPadCommon.h"

// ---------------------------------------------------------------------------
// Shared helper: Identify Ad / Promo items in Home & Search feeds
// ---------------------------------------------------------------------------
static BOOL XPStringContainsAdToken(NSString *str) {
    if (![str isKindOfClass:[NSString class]] || str.length == 0) return NO;
    NSString *lower = str.lowercaseString;
    NSArray<NSString *> *adTokens = @[
        @"fish_home_advertise_card",
        @"advertise_card",
        @"feedad",
        @"feed_ad",
        @"splash_ad",
        @"mamaad",
        @"alimama",
        @"munion",
        @"gdt_ad",
        @"csj_ad",
        @"ks_ad",
        @"baidumobad",
        @"beizi",
        @"ad_card",
        @"adslot"
    ];
    for (NSString *tok in adTokens) {
        if ([lower containsString:tok]) return YES;
    }
    return NO;
}

static BOOL XPIsAdDictionaryWithDepth(NSDictionary *dict, int depth) {
    if (![dict isKindOfClass:[NSDictionary class]] || depth > 2) return NO;
    id adTypeVal = dict[@"adType"];
    BOOL hasAdType = ([adTypeVal isKindOfClass:[NSString class]] && [(NSString *)adTypeVal length] > 0) ||
                     ([adTypeVal isKindOfClass:[NSNumber class]] && [(NSNumber *)adTypeVal boolValue]);
    if (dict[@"mamaAdId"] || dict[@"idle_ad_cid"] || dict[@"adCid"] || dict[@"ad_cid"] ||
        dict[@"adTrack"] || hasAdType || dict[@"advId"] || dict[@"adInfo"] ||
        [dict[@"isAd"] boolValue] || [dict[@"isFeedAd"] boolValue]) {
        return YES;
    }
    if (XPStringContainsAdToken(dict[@"sectionBizCode"]) ||
        XPStringContainsAdToken(dict[@"bizCode"]) ||
        XPStringContainsAdToken(dict[@"cardType"])) {
        return YES;
    }
    if (depth < 2) {
        for (NSString *subKey in @[@"ext", @"trackInfo", @"clickParam", @"args", @"utLogMap"]) {
            id subObj = dict[subKey];
            if ([subObj isKindOfClass:[NSDictionary class]]) {
                if ([subKey isEqualToString:@"clickParam"]) {
                    id impUrls = subObj[@"impUrls"];
                    id clkUrls = subObj[@"clkUrls"] ?: subObj[@"clickUrls"];
                    if (([impUrls isKindOfClass:[NSArray class]] && [(NSArray *)impUrls count] > 0) ||
                        ([clkUrls isKindOfClass:[NSArray class]] && [(NSArray *)clkUrls count] > 0) ||
                        ([impUrls isKindOfClass:[NSString class]] && [(NSString *)impUrls length] > 0) ||
                        ([clkUrls isKindOfClass:[NSString class]] && [(NSString *)clkUrls length] > 0)) {
                        return YES;
                    }
                }
                if (XPIsAdDictionaryWithDepth((NSDictionary *)subObj, depth + 1)) {
                    return YES;
                }
            }
        }
    }
    return NO;
}

static const void *kXPBlockedAdObjKey = &kXPBlockedAdObjKey;

static BOOL XPIsAdBeanWithDepth(id bean, int depth) {
    if (!bean || depth > 2) return NO;
    if ([objc_getAssociatedObject(bean, kXPBlockedAdObjKey) boolValue]) return YES;
    if ([bean respondsToSelector:@selector(isFeedAd)]) {
        if (((BOOL (*)(id, SEL))objc_msgSend)(bean, @selector(isFeedAd))) return YES;
    }
    if ([bean respondsToSelector:@selector(isAd)]) {
        if (((BOOL (*)(id, SEL))objc_msgSend)(bean, @selector(isAd))) return YES;
    }
    if ([bean respondsToSelector:@selector(sectionBizCode)]) {
        id biz = ((id (*)(id, SEL))objc_msgSend)(bean, @selector(sectionBizCode));
        if (XPStringContainsAdToken(biz)) return YES;
    }
    if ([bean respondsToSelector:@selector(bizCode)]) {
        id biz = ((id (*)(id, SEL))objc_msgSend)(bean, @selector(bizCode));
        if (XPStringContainsAdToken(biz)) return YES;
    }
    if ([bean respondsToSelector:@selector(template)]) {
        id tpl = ((id (*)(id, SEL))objc_msgSend)(bean, @selector(template));
        if ([tpl isKindOfClass:[NSDictionary class]]) {
            NSString *name = tpl[@"name"];
            if (XPStringContainsAdToken(name)) return YES;
        } else if ([tpl respondsToSelector:@selector(name)]) {
            id name = ((id (*)(id, SEL))objc_msgSend)(tpl, @selector(name));
            if (XPStringContainsAdToken(name)) return YES;
        }
    }
    if ([bean respondsToSelector:@selector(templateItem)]) {
        id tItem = ((id (*)(id, SEL))objc_msgSend)(bean, @selector(templateItem));
        if ([tItem respondsToSelector:@selector(name)]) {
            id name = ((id (*)(id, SEL))objc_msgSend)(tItem, @selector(name));
            if (XPStringContainsAdToken(name)) return YES;
        }
    }
    SEL tplDataSel = NSSelectorFromString(@"templateData");
    if ([bean respondsToSelector:tplDataSel]) {
        id tData = ((id (*)(id, SEL))objc_msgSend)(bean, tplDataSel);
        if ([tData isKindOfClass:[NSDictionary class]] && XPIsAdDictionaryWithDepth((NSDictionary *)tData, depth)) {
            return YES;
        }
    }
    SEL dxDataSel = NSSelectorFromString(@"dxData");
    if ([bean respondsToSelector:dxDataSel]) {
        id dData = ((id (*)(id, SEL))objc_msgSend)(bean, dxDataSel);
        if ([dData isKindOfClass:[NSDictionary class]] && XPIsAdDictionaryWithDepth((NSDictionary *)dData, depth)) {
            return YES;
        }
    }
    if ([bean respondsToSelector:@selector(ext)]) {
        id ext = ((id (*)(id, SEL))objc_msgSend)(bean, @selector(ext));
        if ([ext isKindOfClass:[NSDictionary class]] && XPIsAdDictionaryWithDepth((NSDictionary *)ext, depth)) {
            return YES;
        }
    }
    if ([bean respondsToSelector:@selector(data)]) {
        id data = ((id (*)(id, SEL))objc_msgSend)(bean, @selector(data));
        if ([data isKindOfClass:[NSDictionary class]] && XPIsAdDictionaryWithDepth((NSDictionary *)data, depth)) {
            return YES;
        }
    }
    if ([bean isKindOfClass:[NSDictionary class]]) {
        if (XPIsAdDictionaryWithDepth((NSDictionary *)bean, depth)) {
            return YES;
        }
    }
    if (depth < 2) {
        SEL objBeanSel = NSSelectorFromString(@"objBean");
        if ([bean respondsToSelector:objBeanSel]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(bean, objBeanSel);
            if (inner && inner != bean && XPIsAdBeanWithDepth(inner, depth + 1)) return YES;
        }
        SEL itemDOSel = NSSelectorFromString(@"itemDO");
        if ([bean respondsToSelector:itemDOSel]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(bean, itemDOSel);
            if (inner && inner != bean && XPIsAdBeanWithDepth(inner, depth + 1)) return YES;
        }
        SEL beanSel = NSSelectorFromString(@"bean");
        if ([bean respondsToSelector:beanSel]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(bean, beanSel);
            if (inner && inner != bean && XPIsAdBeanWithDepth(inner, depth + 1)) return YES;
        }
        SEL modelSel = NSSelectorFromString(@"model");
        if ([bean respondsToSelector:modelSel]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(bean, modelSel);
            if (inner && inner != bean && XPIsAdBeanWithDepth(inner, depth + 1)) return YES;
        }
    }
    return NO;
}

static BOOL XPIsAdBean(id bean) {
    return XPIsAdBeanWithDepth(bean, 0);
}

// ---------------------------------------------------------------------------
// 1. Splash Ads (FMSplashModule, FishSplashAd*, XAdSplashManager, FTSplashAd)
// ---------------------------------------------------------------------------
static IMP orig_FMCommonConfig_getXADSwitch = NULL;
static IMP orig_FMCommonConfig_getXADShowSwitch = NULL;
static BOOL hook_FMCommonConfig_retNO(id self, SEL _cmd) {
    (void)orig_FMCommonConfig_getXADSwitch;
    (void)orig_FMCommonConfig_getXADShowSwitch;
    (void)self; (void)_cmd;
    return NO;
}

static IMP orig_FishSplashTask_launch = NULL;
static void hook_FishSplashTask_launch(id self, SEL _cmd, id cfg) {
    (void)orig_FishSplashTask_launch;
    (void)self; (void)_cmd; (void)cfg;
}

static IMP orig_FMSplash_isShowing = NULL;
static BOOL hook_FMSplash_isShowing(id self, SEL _cmd) {
    (void)orig_FMSplash_isShowing;
    (void)self; (void)_cmd;
    return NO;
}

static IMP orig_FMSplash_retNO_arg = NULL;
static BOOL hook_FMSplash_retNO_arg(id self, SEL _cmd, id arg) {
    (void)orig_FMSplash_retNO_arg;
    (void)self; (void)_cmd; (void)arg;
    return NO;
}

static IMP orig_FMSplash_retNO = NULL;
static BOOL hook_FMSplash_retNO(id self, SEL _cmd) {
    (void)orig_FMSplash_retNO;
    (void)self; (void)_cmd;
    return NO;
}

static void XPPostSplashCompletionNotifications(id splashMod) {
    void (^postBlock)(void) = ^{
        SEL fakeSel = NSSelectorFromString(@"splashFakeView");
        SEL setFakeSel = NSSelectorFromString(@"setSplashFakeView:");
        if (splashMod && [splashMod respondsToSelector:fakeSel]) {
            UIView *fakeView = ((id (*)(id, SEL))objc_msgSend)(splashMod, fakeSel);
            if ([fakeView isKindOfClass:[UIView class]]) {
                [fakeView removeFromSuperview];
            }
            if ([splashMod respondsToSelector:setFakeSel]) {
                ((void (*)(id, SEL, id))objc_msgSend)(splashMod, setFakeSel, nil);
            }
        }
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc postNotificationName:@"FMSplashModuleRemoveFakeView" object:splashMod];
        [nc postNotificationName:@"FMSplashWelcomeDidFinishNotification"
                          object:nil
                        userInfo:@{@"source": @"skipSplash"}];
        [nc postNotificationName:@"DXFishHomeFeedsScrollViewResetNotification" object:nil];
        [nc postNotificationName:@"XAdDidFinishLaunchingNotification" object:nil];
        [nc postNotificationName:@"FishSplashAdDidFinishNotification" object:nil];
    };
    if (NSThread.isMainThread) {
        postBlock();
    } else {
        dispatch_async(dispatch_get_main_queue(), postBlock);
    }
}

static void XPScheduleSplashFallbackCheck(id splashMod, double delaySec) {
    __weak id weakMod = splashMod;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delaySec * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        id mod = weakMod;
        UIWindow *win = XPActiveKeyWindow();
        UIViewController *rootVC = win.rootViewController;
        if (!rootVC) return;
        if ([NSStringFromClass([rootVC class]) isEqualToString:@"FMRootViewController"]) {
            BOOL splashRemoved = NO;
            @try {
                id val = [rootVC valueForKey:@"isSplashViewRemoved"];
                if ([val respondsToSelector:@selector(boolValue)]) {
                    splashRemoved = [val boolValue];
                }
            } @catch (__unused NSException *ex) {
                splashRemoved = YES;
            }
            if (!splashRemoved) {
                XPLog(@"Re-posting splash completion notifications for FMRootViewController");
                XPPostSplashCompletionNotifications(mod);
            }
        }
    });
}

static void XPFinishSplashModule(id splashMod) {
    if (!splashMod) return;
    SEL finishSel = NSSelectorFromString(@"fishSplashAdDidFinish");
    if ([splashMod respondsToSelector:finishSel]) {
        ((void (*)(id, SEL))objc_msgSend)(splashMod, finishSel);
    }
    XPPostSplashCompletionNotifications(splashMod);
    XPScheduleSplashFallbackCheck(splashMod, 0.2);
    XPScheduleSplashFallbackCheck(splashMod, 0.9);
}

static IMP orig_FMSplash_loadAd = NULL;
static void hook_FMSplash_loadAd(id self, SEL _cmd) {
    (void)orig_FMSplash_loadAd;
    (void)_cmd;
    XPFinishSplashModule(self);
}

static IMP orig_FMSplash_showSplash = NULL;
static void hook_FMSplash_showSplash(id self, SEL _cmd) {
    (void)orig_FMSplash_showSplash;
    (void)_cmd;
    XPFinishSplashModule(self);
}

static IMP orig_FMSplash_showToC = NULL;
static void hook_FMSplash_showToC(id self, SEL _cmd, id arg) {
    (void)orig_FMSplash_showToC;
    (void)_cmd; (void)arg;
    XPFinishSplashModule(self);
}

static IMP orig_FMSplash_didBecomeActive = NULL;
static void hook_FMSplash_didBecomeActive(id self, SEL _cmd, id notif) {
    (void)orig_FMSplash_didBecomeActive;
    (void)_cmd; (void)notif;
    XPFinishSplashModule(self);
}

static IMP orig_FishSplashLoader_noop = NULL;
static void hook_FishSplashLoader_finish(id self, SEL _cmd) {
    (void)orig_FishSplashLoader_noop;
    if ([self respondsToSelector:@selector(fishSplashAdDidFinish)]) {
        ((void (*)(id, SEL))objc_msgSend)(self, @selector(fishSplashAdDidFinish));
    }
}

static IMP orig_FishSplashMgr_setup = NULL;
static void hook_FishSplashMgr_setup(id self, SEL _cmd) {
    (void)orig_FishSplashMgr_setup;
}

static IMP orig_XAdSplash_noop = NULL;
static void hook_XAdSplash_noop(id self, SEL _cmd) {
    (void)orig_XAdSplash_noop;
}

static IMP orig_XAdSplash_retNil = NULL;
static id hook_XAdSplash_retNil(id self, SEL _cmd, id arg) {
    (void)orig_XAdSplash_retNil;
    (void)arg;
    return nil;
}

static IMP orig_XAdSplash_retNO = NULL;
static BOOL hook_XAdSplash_retNO(id self, SEL _cmd, id arg) {
    (void)orig_XAdSplash_retNO;
    (void)arg;
    return NO;
}

static IMP orig_FTSplash_loadAndShow = NULL;
static void hook_FTSplash_loadAndShow(id self, SEL _cmd, id rootVC) {
    (void)orig_FTSplash_loadAndShow;
    (void)rootVC;
    if ([self respondsToSelector:@selector(tem_baseAdDidFinish:)]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self, @selector(tem_baseAdDidFinish:), nil);
    }
}

static IMP orig_FTSplash_loadData = NULL;
static void hook_FTSplash_loadData(id self, SEL _cmd) {
    (void)orig_FTSplash_loadData;
}

// ---------------------------------------------------------------------------
// 2. Third-Party Ad Mediation SDKs (CSJ / GroMore / GDT / KS / Baidu / BeiZi / IFLY)
// ---------------------------------------------------------------------------
static IMP orig_FishThirdParty_setup = NULL;
static void hook_FishThirdParty_setup(id self, SEL _cmd, void (^completion)(BOOL, NSError *)) {
    (void)orig_FishThirdParty_setup;
    if (completion) {
        completion(NO, nil);
    }
}

static IMP orig_BUAd_start = NULL;
static void hook_BUAd_start(id self, SEL _cmd, void (^completion)(BOOL, NSError *)) {
    (void)orig_BUAd_start;
    if (completion) {
        completion(NO, nil);
    }
}

static IMP orig_ABU_noop = NULL;
static void hook_ABU_noop(id self, SEL _cmd) {
    (void)orig_ABU_noop;
}

static IMP orig_ABU_argNoop = NULL;
static void hook_ABU_argNoop(id self, SEL _cmd, id arg) {
    (void)orig_ABU_argNoop;
    (void)arg;
}

static IMP orig_ABU_init2 = NULL;
static void hook_ABU_init2(id self, SEL _cmd, id appId, id cfg) {
    (void)orig_ABU_init2;
    (void)appId; (void)cfg;
}

static IMP orig_ABU_init3 = NULL;
static void hook_ABU_init3(id self, SEL _cmd, id appId, id cfg, void (^completion)(BOOL, NSError *)) {
    (void)orig_ABU_init3;
    (void)appId; (void)cfg;
    if (completion) {
        completion(NO, nil);
    }
}

static IMP orig_ABU_setupAdn = NULL;
static void hook_ABU_setupAdn(id self, SEL _cmd, id cfg, void (^completion)(BOOL, NSError *)) {
    (void)orig_ABU_setupAdn;
    (void)cfg;
    if (completion) {
        completion(NO, nil);
    }
}

static IMP orig_GDT_boolArg = NULL;
static BOOL hook_GDT_boolArg(id self, SEL _cmd, id arg) {
    (void)orig_GDT_boolArg;
    (void)arg;
    return NO;
}

static IMP orig_GDT_start = NULL;
static void hook_GDT_start(id self, SEL _cmd, void (^completion)(BOOL, NSError *)) {
    (void)orig_GDT_start;
    if (completion) {
        completion(NO, nil);
    }
}

static IMP orig_KS_noopArg = NULL;
static void hook_KS_noopArg(id self, SEL _cmd, id arg) {
    (void)orig_KS_noopArg;
    (void)arg;
}

static IMP orig_KS_loadFeed = NULL;
static void hook_KS_loadFeed(id self, SEL _cmd, NSInteger count) {
    (void)orig_KS_loadFeed;
    (void)count;
}

static IMP orig_KS_splashNoop = NULL;
static void hook_KS_splashNoop(id self, SEL _cmd) {
    (void)orig_KS_splashNoop;
}

static IMP orig_Baidu_start = NULL;
static void hook_Baidu_start(id self, SEL _cmd) {
    (void)orig_Baidu_start;
}

static IMP orig_BeiZi_cfg1 = NULL;
static void hook_BeiZi_cfg1(id self, SEL _cmd, id appId) {
    (void)orig_BeiZi_cfg1;
    (void)appId;
}

static IMP orig_BeiZi_cfg2 = NULL;
static void hook_BeiZi_cfg2(id self, SEL _cmd, id appId, id block) {
    (void)orig_BeiZi_cfg2;
    (void)appId; (void)block;
}

static IMP orig_IFLY_token = NULL;
static id hook_IFLY_token(id self, SEL _cmd, id unitId, NSError **err) {
    (void)orig_IFLY_token;
    (void)unitId;
    if (err) *err = nil;
    return nil;
}

// ---------------------------------------------------------------------------
// 3. Reward Ads, FishAds Module, Floating Ball, Munion
// ---------------------------------------------------------------------------
static IMP orig_FMFishAdsModule_launch = NULL;
static BOOL hook_FMFishAdsModule_launch(id self, SEL _cmd, id app, id opts) {
    (void)orig_FMFishAdsModule_launch;
    (void)app; (void)opts;
    return YES;
}

static IMP orig_FMFishAdsModule_mall = NULL;
static void hook_FMFishAdsModule_mall(id self, SEL _cmd, id code, id sid, id stype, id backup, id vc, void (^completion)(BOOL, NSError *)) {
    (void)orig_FMFishAdsModule_mall;
    (void)code; (void)sid; (void)stype; (void)backup; (void)vc;
    if (completion) {
        completion(NO, nil);
    }
}

static IMP orig_FMFishAdsMgr_loadReward = NULL;
static void hook_FMFishAdsMgr_loadReward(id self, SEL _cmd, id url, id vc, id handler) {
    (void)orig_FMFishAdsMgr_loadReward;
    (void)url; (void)vc; (void)handler;
}

static IMP orig_FishReward_loadAd = NULL;
static void hook_FishReward_loadAd(id self, SEL _cmd) {
    (void)orig_FishReward_loadAd;
}

static IMP orig_FloatingBall_invoke = NULL;
static BOOL hook_FloatingBall_invoke(id self, SEL _cmd, id method, id params, id callback) {
    (void)orig_FloatingBall_invoke;
    (void)method; (void)params; (void)callback;
    return NO;
}

static IMP orig_DXFloatingBall_createView = NULL;
static UIView *hook_DXFloatingBall_createView(id self, SEL _cmd) {
    (void)orig_DXFloatingBall_createView;
    UIView *v = [[UIView alloc] initWithFrame:CGRectZero];
    v.hidden = YES;
    v.userInteractionEnabled = NO;
    return v;
}

static IMP orig_DXFloatingBall_render = NULL;
static void hook_DXFloatingBall_render(id self, SEL _cmd, UIView *view) {
    (void)orig_DXFloatingBall_render;
    if ([view isKindOfClass:[UIView class]]) {
        view.hidden = YES;
        view.frame = CGRectZero;
    }
}

static IMP orig_DXFloatingBall_boolArg = NULL;
static BOOL hook_DXFloatingBall_boolArg(id self, SEL _cmd, id arg) {
    (void)orig_DXFloatingBall_boolArg;
    (void)arg;
    return NO;
}

static IMP orig_MunionInit_launch = NULL;
static void hook_MunionInit_launch(id self, SEL _cmd, id cfg) {
    (void)orig_MunionInit_launch;
    (void)cfg;
}

static IMP orig_Munion_retNil1 = NULL;
static id hook_Munion_retNil1(id self, SEL _cmd, id a) {
    (void)orig_Munion_retNil1;
    (void)a;
    return nil;
}

static IMP orig_Munion_retNil2 = NULL;
static id hook_Munion_retNil2(id self, SEL _cmd, id a, id b) {
    (void)orig_Munion_retNil2;
    (void)a; (void)b;
    return nil;
}

static IMP orig_Munion_retNilBool = NULL;
static id hook_Munion_retNilBool(id self, SEL _cmd, id a, BOOL b) {
    (void)orig_Munion_retNilBool;
    (void)a; (void)b;
    return nil;
}

// ---------------------------------------------------------------------------
// 4. Feed Ad Filtering & Selective PopLayer Suppression
// ---------------------------------------------------------------------------
static IMP orig_FeedsInsert_need = NULL;
static BOOL hook_FeedsInsert_need(id self, SEL _cmd, id event, id engine) {
    (void)orig_FeedsInsert_need;
    (void)event; (void)engine;
    return NO;
}

static IMP orig_FeedsInsert_handler = NULL;
static void hook_FeedsInsert_handler(id self, SEL _cmd, id event, id engine) {
    (void)orig_FeedsInsert_handler;
    (void)event; (void)engine;
}

static IMP orig_AwesomeCell_mamaAdID = NULL;
static id hook_AwesomeCell_mamaAdID(id self, SEL _cmd, id bean) {
    if (XPIsAdBean(bean)) return nil;
    return orig_AwesomeCell_mamaAdID ? ((id (*)(id, SEL, id))orig_AwesomeCell_mamaAdID)(self, _cmd, bean) : nil;
}

static const void *kXPHomeBlockedAdIPsKey = &kXPHomeBlockedAdIPsKey;
static const void *kXPHomePendingInvalidationKey = &kXPHomePendingInvalidationKey;
static const void *kXPHomeLastItemCountKey = &kXPHomeLastItemCountKey;

static id XPAdapterItemAtIndexPath(id adapter, NSIndexPath *indexPath);

static UICollectionView *XPFindParentCollectionView(UIView *view) {
    UIView *cur = view ? view.superview : nil;
    while (cur) {
        if ([cur isKindOfClass:[UICollectionView class]]) {
            return (UICollectionView *)cur;
        }
        cur = cur.superview;
    }
    return nil;
}

static BOOL XPIsBlockedAdIndexPathInCV(UICollectionView *cv, NSIndexPath *ip) {
    if (!cv || !ip) return NO;
    NSMutableSet<NSIndexPath *> *set = objc_getAssociatedObject(cv, kXPHomeBlockedAdIPsKey);
    return (set && [set containsObject:ip]);
}

static void XPMarkLateBlockedAdCell(UICollectionViewCell *cell, NSIndexPath *ip, id itemObj) {
    if (itemObj) {
        objc_setAssociatedObject(itemObj, kXPBlockedAdObjKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UICollectionView *cv = XPFindParentCollectionView(cell);
    if (!cv) return;
    if (!ip) ip = [cv indexPathForCell:cell];
    if (!ip) return;
    id wrapper = XPAdapterItemAtIndexPath(cv.dataSource, ip) ?: XPAdapterItemAtIndexPath(cv.delegate, ip);
    if (wrapper) {
        objc_setAssociatedObject(wrapper, kXPBlockedAdObjKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableSet<NSIndexPath *> *set = objc_getAssociatedObject(cv, kXPHomeBlockedAdIPsKey);
    if (!set) {
        set = [NSMutableSet set];
        objc_setAssociatedObject(cv, kXPHomeBlockedAdIPsKey, set, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [set addObject:ip];
    // Only invalidate layout if the ad cell actually occupies non-zero height.
    if (cell.bounds.size.height > 1.0 && ![objc_getAssociatedObject(cv, kXPHomePendingInvalidationKey) boolValue]) {
        objc_setAssociatedObject(cv, kXPHomePendingInvalidationKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        __weak UICollectionView *weakCV = cv;
        dispatch_async(dispatch_get_main_queue(), ^{
            UICollectionView *strongCV = weakCV;
            if (!strongCV) return;
            objc_setAssociatedObject(strongCV, kXPHomePendingInvalidationKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [strongCV.collectionViewLayout invalidateLayout];
        });
    }
}

static IMP orig_CV_reloadData_ad = NULL;
static void hook_CV_reloadData_ad(UICollectionView *self, SEL _cmd) {
    // Only clear index-path cache on pull-to-refresh / reset (when item count drops),
    // NOT during load-more (when item count grows), so collapsed ads never pop back and scramble items.
    NSInteger prevCount = [objc_getAssociatedObject(self, kXPHomeLastItemCountKey) integerValue];
    NSInteger curCount = 0;
    if (self.dataSource && [self.dataSource respondsToSelector:@selector(collectionView:numberOfItemsInSection:)]) {
        NSInteger secs = [self.dataSource respondsToSelector:@selector(numberOfSectionsInCollectionView:)]
            ? [self.dataSource numberOfSectionsInCollectionView:self]
            : 1;
        for (NSInteger s = 0; s < secs && s < 4; s++) {
            curCount += [self.dataSource collectionView:self numberOfItemsInSection:s];
        }
    }
    if (curCount < prevCount) {
        NSMutableSet *set = objc_getAssociatedObject(self, kXPHomeBlockedAdIPsKey);
        if (set.count > 0) [set removeAllObjects];
    }
    objc_setAssociatedObject(self, kXPHomeLastItemCountKey, @(curCount), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ((void (*)(id, SEL))orig_CV_reloadData_ad)(self, _cmd);
}

static IMP orig_AwesomeCell_bindBean = NULL;
static void hook_AwesomeCell_bindBean(UICollectionViewCell *self, SEL _cmd, id bean, NSIndexPath *indexPath) {
    if (XPIsAdBean(bean)) {
        self.hidden = YES;
        self.contentView.hidden = YES;
        XPMarkLateBlockedAdCell(self, indexPath, bean);
        return;
    }
    self.hidden = NO;
    self.contentView.hidden = NO;
    ((void (*)(id, SEL, id, id))orig_AwesomeCell_bindBean)(self, _cmd, bean, indexPath);
}

static IMP orig_AwesomeCell_sizeForComp = NULL;
static CGSize hook_AwesomeCell_sizeForComp(id self, SEL _cmd, id comp, NSIndexPath *indexPath) {
    if (XPIsAdBean(comp)) return CGSizeZero;
    return ((CGSize (*)(id, SEL, id, id))orig_AwesomeCell_sizeForComp)(self, _cmd, comp, indexPath);
}

static IMP orig_HomeDXCell_sizeForModel = NULL;
static CGSize hook_HomeDXCell_sizeForModel(id self, SEL _cmd, id model, id engine, NSIndexPath *indexPath) {
    if (XPIsAdBean(model)) return CGSizeZero;
    return ((CGSize (*)(id, SEL, id, id, id))orig_HomeDXCell_sizeForModel)(self, _cmd, model, engine, indexPath);
}

static IMP orig_HomeDXCell_sizeForComp = NULL;
static CGSize hook_HomeDXCell_sizeForComp(id self, SEL _cmd, id comp, NSIndexPath *indexPath) {
    if (XPIsAdBean(comp)) return CGSizeZero;
    return ((CGSize (*)(id, SEL, id, id))orig_HomeDXCell_sizeForComp)(self, _cmd, comp, indexPath);
}

static IMP orig_HomeDXCell_bindComp = NULL;
static void hook_HomeDXCell_bindComp(UICollectionViewCell *self, SEL _cmd, id comp, NSIndexPath *indexPath) {
    if (XPIsAdBean(comp)) {
        self.hidden = YES;
        self.contentView.hidden = YES;
        XPMarkLateBlockedAdCell(self, indexPath, comp);
        return;
    }
    self.hidden = NO;
    self.contentView.hidden = NO;
    ((void (*)(id, SEL, id, id))orig_HomeDXCell_bindComp)(self, _cmd, comp, indexPath);
}

static IMP orig_HomeDXCell_bindModel = NULL;
static void hook_HomeDXCell_bindModel(UICollectionViewCell *self, SEL _cmd, id model, id engine, NSIndexPath *indexPath) {
    if (XPIsAdBean(model)) {
        self.hidden = YES;
        self.contentView.hidden = YES;
        XPMarkLateBlockedAdCell(self, indexPath, model);
        return;
    }
    self.hidden = NO;
    self.contentView.hidden = NO;
    ((void (*)(id, SEL, id, id, id))orig_HomeDXCell_bindModel)(self, _cmd, model, engine, indexPath);
}

static NSArray *XPFilterAdItems(NSArray *items) {
    if (![items isKindOfClass:[NSArray class]] || items.count == 0) return items;
    NSMutableArray *filtered = [NSMutableArray arrayWithCapacity:items.count];
    for (id obj in items) {
        if (!XPIsAdBean(obj)) {
            [filtered addObject:obj];
        }
    }
    return filtered;
}

static id XPAdapterItemAtIndexPath(id adapter, NSIndexPath *indexPath) {
    if (!adapter || !indexPath) return nil;
    SEL itemAtSel = NSSelectorFromString(@"itemAtIndexPath:");
    if ([adapter respondsToSelector:itemAtSel]) {
        return ((id (*)(id, SEL, id))objc_msgSend)(adapter, itemAtSel, indexPath);
    }
    SEL findItemSel = NSSelectorFromString(@"findItemAtIndexPath:");
    if ([adapter respondsToSelector:findItemSel]) {
        return ((id (*)(id, SEL, id))objc_msgSend)(adapter, findItemSel, indexPath);
    }
    return nil;
}

static IMP orig_HomeNativeAdapter_addItems = NULL;
static void hook_HomeNativeAdapter_addItems(id self, SEL _cmd, NSArray *items, NSInteger section) {
    NSArray *clean = XPFilterAdItems(items);
    ((void (*)(id, SEL, id, NSInteger))orig_HomeNativeAdapter_addItems)(self, _cmd, clean, section);
}

static IMP orig_HomeNativeAdapter_addItemsAtIdx = NULL;
static void hook_HomeNativeAdapter_addItemsAtIdx(id self, SEL _cmd, NSArray *items, NSInteger section, NSInteger startIdx) {
    NSArray *clean = XPFilterAdItems(items);
    ((void (*)(id, SEL, id, NSInteger, NSInteger))orig_HomeNativeAdapter_addItemsAtIdx)(self, _cmd, clean, section, startIdx);
}

static IMP orig_HomeNativeAdapter_sizeForItem = NULL;
static CGSize hook_HomeNativeAdapter_sizeForItem(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSIndexPath *ip) {
    if (XPIsBlockedAdIndexPathInCV(cv, ip) || XPIsAdBean(XPAdapterItemAtIndexPath(self, ip))) return CGSizeZero;
    return ((CGSize (*)(id, SEL, id, id, id))orig_HomeNativeAdapter_sizeForItem)(self, _cmd, cv, layout, ip);
}

static IMP orig_Style1Adapter_sizeForItem = NULL;
static CGSize hook_Style1Adapter_sizeForItem(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSIndexPath *ip) {
    if (XPIsBlockedAdIndexPathInCV(cv, ip) || XPIsAdBean(XPAdapterItemAtIndexPath(self, ip))) return CGSizeZero;
    return ((CGSize (*)(id, SEL, id, id, id))orig_Style1Adapter_sizeForItem)(self, _cmd, cv, layout, ip);
}

static IMP orig_FY26InnerAdapter_addItemsForSection = NULL;
static void hook_FY26InnerAdapter_addItemsForSection(id self, SEL _cmd, NSArray *items, NSInteger section) {
    NSArray *clean = XPFilterAdItems(items);
    ((void (*)(id, SEL, id, NSInteger))orig_FY26InnerAdapter_addItemsForSection)(self, _cmd, clean, section);
}

static IMP orig_FY26InnerAdapter_sizeForItem = NULL;
static CGSize hook_FY26InnerAdapter_sizeForItem(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSIndexPath *ip) {
    if (XPIsBlockedAdIndexPathInCV(cv, ip) || XPIsAdBean(XPAdapterItemAtIndexPath(self, ip))) return CGSizeZero;
    return ((CGSize (*)(id, SEL, id, id, id))orig_FY26InnerAdapter_sizeForItem)(self, _cmd, cv, layout, ip);
}

static IMP orig_FY26CrowdAdapter_addItemsForSection = NULL;
static void hook_FY26CrowdAdapter_addItemsForSection(id self, SEL _cmd, NSArray *items, NSInteger section) {
    NSArray *clean = XPFilterAdItems(items);
    ((void (*)(id, SEL, id, NSInteger))orig_FY26CrowdAdapter_addItemsForSection)(self, _cmd, clean, section);
}

static IMP orig_FY26CrowdAdapter_sizeForItem = NULL;
static CGSize hook_FY26CrowdAdapter_sizeForItem(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSIndexPath *ip) {
    if (XPIsBlockedAdIndexPathInCV(cv, ip) || XPIsAdBean(XPAdapterItemAtIndexPath(self, ip))) return CGSizeZero;
    return ((CGSize (*)(id, SEL, id, id, id))orig_FY26CrowdAdapter_sizeForItem)(self, _cmd, cv, layout, ip);
}

static IMP orig_FMCollAdapter_addItem = NULL;
static void hook_FMCollAdapter_addItem(id self, SEL _cmd, id item) {
    if (XPIsAdBean(item)) return;
    ((void (*)(id, SEL, id))orig_FMCollAdapter_addItem)(self, _cmd, item);
}

static IMP orig_FMCollAdapter_addItemForSection = NULL;
static void hook_FMCollAdapter_addItemForSection(id self, SEL _cmd, id item, NSInteger section) {
    if (XPIsAdBean(item)) return;
    ((void (*)(id, SEL, id, NSInteger))orig_FMCollAdapter_addItemForSection)(self, _cmd, item, section);
}

static IMP orig_FMCollAdapter_addItemList = NULL;
static void hook_FMCollAdapter_addItemList(id self, SEL _cmd, NSArray *items) {
    NSArray *clean = XPFilterAdItems(items);
    ((void (*)(id, SEL, id))orig_FMCollAdapter_addItemList)(self, _cmd, clean);
}

static IMP orig_FMCollAdapter_addItemListForSection = NULL;
static void hook_FMCollAdapter_addItemListForSection(id self, SEL _cmd, NSArray *items, NSInteger section) {
    NSArray *clean = XPFilterAdItems(items);
    ((void (*)(id, SEL, id, NSInteger))orig_FMCollAdapter_addItemListForSection)(self, _cmd, clean, section);
}

static IMP orig_FMCollAdapter_insertItem = NULL;
static void hook_FMCollAdapter_insertItem(id self, SEL _cmd, id item, NSIndexPath *ip) {
    if (XPIsAdBean(item)) return;
    ((void (*)(id, SEL, id, id))orig_FMCollAdapter_insertItem)(self, _cmd, item, ip);
}

static IMP orig_FMCollAdapter_insertItemList = NULL;
static void hook_FMCollAdapter_insertItemList(id self, SEL _cmd, NSArray *items, NSIndexPath *ip) {
    NSArray *clean = XPFilterAdItems(items);
    if (!clean || clean.count == 0) return;
    ((void (*)(id, SEL, id, id))orig_FMCollAdapter_insertItemList)(self, _cmd, clean, ip);
}

static IMP orig_FMCollAdapter_replaceItem = NULL;
static void hook_FMCollAdapter_replaceItem(id self, SEL _cmd, id item, NSIndexPath *ip) {
    if (XPIsAdBean(item)) {
        SEL removeSel = NSSelectorFromString(@"removeItemAtIndexPath:");
        if ([self respondsToSelector:removeSel]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self, removeSel, ip);
        }
        return;
    }
    ((void (*)(id, SEL, id, id))orig_FMCollAdapter_replaceItem)(self, _cmd, item, ip);
}

static IMP orig_FMCollAdapter_sizeForItem = NULL;
static CGSize hook_FMCollAdapter_sizeForItem(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSIndexPath *ip) {
    if (XPIsBlockedAdIndexPathInCV(cv, ip) || XPIsAdBean(XPAdapterItemAtIndexPath(self, ip))) return CGSizeZero;
    return ((CGSize (*)(id, SEL, id, id, id))orig_FMCollAdapter_sizeForItem)(self, _cmd, cv, layout, ip);
}

// ---------------------------------------------------------------------------
// 5. "我的" Promo Block Removal (MyCommunityView / Basic_Native_my_community)
// ---------------------------------------------------------------------------
static const void *kXPAccountBlockedSec0RowsKey = &kXPAccountBlockedSec0RowsKey;
static const void *kXPAccountSec0LastCountKey = &kXPAccountSec0LastCountKey;
static const void *kXPAccountPendingInvalidationKey = &kXPAccountPendingInvalidationKey;
static const void *kXPMyCommunityRowsKey = &kXPMyCommunityRowsKey;

static void XPCollectDXWidgetNodeStrings(id node, NSMutableArray<NSString *> *outStrings, int depth, int *ioBudget) {
    if (!node || depth > 12 || !ioBudget || *ioBudget <= 0) return;
    (*ioBudget)--;

    SEL textSel = NSSelectorFromString(@"text");
    if ([node respondsToSelector:textSel]) {
        id t = ((id (*)(id, SEL))objc_msgSend)(node, textSel);
        if ([t isKindOfClass:[NSString class]] && [(NSString *)t length] > 0) {
            [outStrings addObject:(NSString *)t];
        } else if ([t isKindOfClass:[NSAttributedString class]]) {
            NSString *s = [(NSAttributedString *)t string];
            if (s.length > 0) [outStrings addObject:s];
        }
    }
    SEL a11yTextSel = NSSelectorFromString(@"accessibilityText");
    if ([node respondsToSelector:a11yTextSel]) {
        id a = ((id (*)(id, SEL))objc_msgSend)(node, a11yTextSel);
        if ([a isKindOfClass:[NSString class]] && [(NSString *)a length] > 0) {
            [outStrings addObject:(NSString *)a];
        }
    }
    SEL childrenSel = NSSelectorFromString(@"children");
    if ([node respondsToSelector:childrenSel]) {
        id children = ((id (*)(id, SEL))objc_msgSend)(node, childrenSel);
        if ([children isKindOfClass:[NSArray class]]) {
            for (id child in (NSArray *)children) {
                XPCollectDXWidgetNodeStrings(child, outStrings, depth + 1, ioBudget);
                if (*ioBudget <= 0) break;
            }
        }
    }
}

static void XPCollectAccountViewStringsAndClasses(UIView *view,
                                                  NSMutableArray<NSString *> *outStrings,
                                                  NSMutableArray<NSString *> *outClasses,
                                                  int depth,
                                                  int *ioBudget) {
    if (!view || depth > 12 || !ioBudget || *ioBudget <= 0) return;
    (*ioBudget)--;

    NSString *clsName = NSStringFromClass([view class]);
    if (clsName.length > 0) {
        [outClasses addObject:clsName];
    }

    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)view).text;
        if (t.length > 0) [outStrings addObject:t];
    } else if ([view isKindOfClass:[UIButton class]]) {
        NSString *t = ((UIButton *)view).currentTitle;
        if (t.length > 0) [outStrings addObject:t];
    } else if ([view isKindOfClass:[UITextView class]]) {
        NSString *t = ((UITextView *)view).text;
        if (t.length > 0) [outStrings addObject:t];
    }

    NSString *a11y = view.accessibilityLabel;
    if (a11y.length > 0) [outStrings addObject:a11y];

    Class dxRootCls = objc_getClass("DXRootView");
    if (dxRootCls && [view isKindOfClass:dxRootCls]) {
        SEL viewItemSel = NSSelectorFromString(@"viewItem");
        if ([view respondsToSelector:viewItemSel]) {
            id item = ((id (*)(id, SEL))objc_msgSend)(view, viewItemSel);
            SEL nameSel = NSSelectorFromString(@"name");
            if ([item respondsToSelector:nameSel]) {
                id n = ((id (*)(id, SEL))objc_msgSend)(item, nameSel);
                if ([n isKindOfClass:[NSString class]] && [(NSString *)n length] > 0) {
                    [outClasses addObject:(NSString *)n];
                }
            }
        }
        SEL widgetSel = NSSelectorFromString(@"widget");
        if ([view respondsToSelector:widgetSel]) {
            id rootWidget = ((id (*)(id, SEL))objc_msgSend)(view, widgetSel);
            int dxBudget = 160;
            XPCollectDXWidgetNodeStrings(rootWidget, outStrings, 0, &dxBudget);
        }
    }

    for (UIView *sub in view.subviews) {
        XPCollectAccountViewStringsAndClasses(sub, outStrings, outClasses, depth + 1, ioBudget);
        if (*ioBudget <= 0) break;
    }
}

static BOOL XPStringArrayContainsAny(NSArray<NSString *> *strings, NSArray<NSString *> *needles) {
    for (NSString *s in strings) {
        for (NSString *n in needles) {
            if ([s containsString:n]) {
                return YES;
            }
        }
    }
    return NO;
}

static BOOL XPShouldHideAccountSection0Cell(UIView *cell) {
    if (!cell) return NO;

    NSString *reuseId = nil;
    if ([cell isKindOfClass:[UICollectionViewCell class]]) {
        reuseId = ((UICollectionViewCell *)cell).reuseIdentifier;
    } else if ([cell isKindOfClass:[UITableViewCell class]]) {
        reuseId = ((UITableViewCell *)cell).reuseIdentifier;
    }

    if ([reuseId containsString:@"TopUserInfo"] ||
        [reuseId containsString:@"UserAvatar"] ||
        [reuseId containsString:@"FloatingUserInfo"]) {
        return NO;
    }

    NSMutableArray<NSString *> *strings = [NSMutableArray array];
    NSMutableArray<NSString *> *classes = [NSMutableArray array];
    if (reuseId.length > 0) {
        [classes addObject:reuseId];
    }
    int budget = 180;
    XPCollectAccountViewStringsAndClasses(cell, strings, classes, 0, &budget);

    // Protected whitelist (user header, settings, quick links, 我的交易, 猜你喜欢)
    NSArray<NSString *> *protectedClasses = @[
        @"TopUserInfo", @"XAccountUserAvatar", @"FloatingUserInfo"
    ];
    if (XPStringArrayContainsAny(classes, protectedClasses)) {
        return NO;
    }

    NSArray<NSString *> *protectedTexts = @[
        @"官方客服", @"设置", @"我的收藏", @"历史浏览", @"我的关注", @"红包卡券",
        @"我的交易", @"在闲鱼赚了", @"发闲置", @"我发布的", @"我卖出的", @"我买到的", @"我可卖的"
    ];
    if (XPStringArrayContainsAny(strings, protectedTexts)) {
        return NO;
    }

    // Removed Section 0 promo/recycle/community/guess-you-like blocks
    NSArray<NSString *> *blockedClasses = @[
        @"MyCommunity", @"Basic_Native_my_community", @"my_community"
    ];
    if (XPStringArrayContainsAny(classes, blockedClasses)) {
        return YES;
    }

    NSArray<NSString *> *blockedTexts = @[
        @"闲鱼币", @"神奇鱼塘", @"闲鱼游戏", @"公益宝贝", @"闲鱼圈子",
        @"现金签到", @"邀好友赚现金", @"免费短剧", @"闲鱼给物社",
        @"闲鱼回收", @"免费上门质检", @"猜你想卖", @"竞价更高", @"预估赚",
        @"超级曝光", @"托管无忧卖", @"闲鱼小法庭", @"闲鱼公约",
        @"猜你喜欢"
    ];
    if (XPStringArrayContainsAny(strings, blockedTexts)) {
        return YES;
    }
    return NO;
}

static NSMutableIndexSet *XPBlockedAccountSec0Rows(id container, BOOL create) {
    NSMutableIndexSet *set = objc_getAssociatedObject(container, kXPAccountBlockedSec0RowsKey);
    if (!set && create) {
        set = [NSMutableIndexSet indexSet];
        objc_setAssociatedObject(container, kXPAccountBlockedSec0RowsKey, set, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return set;
}

static NSMutableSet<NSIndexPath *> *XPBlockedRowsForContainer(id container, BOOL create) {
    NSMutableSet<NSIndexPath *> *set = objc_getAssociatedObject(container, kXPMyCommunityRowsKey);
    if (!set && create) {
        set = [NSMutableSet set];
        objc_setAssociatedObject(container, kXPMyCommunityRowsKey, set, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return set;
}

static void XPScheduleSPNLayoutInvalidation(UICollectionView *cv) {
    if (!cv) return;
    NSNumber *pending = objc_getAssociatedObject(cv, kXPAccountPendingInvalidationKey);
    if (pending.boolValue) return;
    objc_setAssociatedObject(cv, kXPAccountPendingInvalidationKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UICollectionView *weakCV = cv;
    dispatch_async(dispatch_get_main_queue(), ^{
        UICollectionView *strongCV = weakCV;
        if (!strongCV) return;
        objc_setAssociatedObject(strongCV, kXPAccountPendingInvalidationKey, @NO, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [strongCV.collectionViewLayout invalidateLayout];
        [strongCV setNeedsLayout];
    });
}

static IMP orig_MyCommunity_numItems = NULL;
static NSInteger hook_MyCommunity_numItems(id self, SEL _cmd, UICollectionView *cv, NSInteger section) {
    (void)orig_MyCommunity_numItems;
    (void)cv;
    (void)section;
    return 0;
}

static IMP orig_MyCommunity_layoutSubviews = NULL;
static void hook_MyCommunity_layoutSubviews(UIView *self, SEL _cmd) {
    ((void (*)(id, SEL))orig_MyCommunity_layoutSubviews)(self, _cmd);
    self.hidden = YES;
    self.alpha = 0.0;
}

static IMP orig_SPNNew_numItems = NULL;
static NSInteger hook_SPNNew_numItems(id self, SEL _cmd, UICollectionView *cv, NSInteger section) {
    // Remove "猜你喜欢" recommended feed sections (section > 0) on "我的" page
    if (section > 0 && XPIsAccountSPNContainerView(self)) {
        return 0;
    }
    NSInteger count = ((NSInteger (*)(id, SEL, id, NSInteger))orig_SPNNew_numItems)(self, _cmd, cv, section);
    if (section == 0 && XPIsAccountSPNContainerView(self)) {
        NSNumber *prev = objc_getAssociatedObject(self, kXPAccountSec0LastCountKey);
        if (prev && prev.integerValue != count) {
            NSMutableIndexSet *blocked = XPBlockedAccountSec0Rows(self, NO);
            if (blocked.count > 0) {
                [blocked removeAllIndexes];
            }
        }
        objc_setAssociatedObject(self, kXPAccountSec0LastCountKey, @(count), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return count;
}

static IMP orig_SPNNew_sizeForItem = NULL;
static CGSize hook_SPNNew_sizeForItem(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSIndexPath *ip) {
    if (ip && XPIsAccountSPNContainerView(self)) {
        if (ip.section > 0) return CGSizeZero;
        if (ip.section == 0) {
            NSMutableIndexSet *blocked = XPBlockedAccountSec0Rows(self, NO);
            if (blocked && ip.item >= 0 && [blocked containsIndex:(NSUInteger)ip.item]) {
                return CGSizeZero;
            }
        }
    }
    CGSize size = ((CGSize (*)(id, SEL, id, id, id))orig_SPNNew_sizeForItem)(self, _cmd, cv, layout, ip);
    if (XPIsAccountSPNContainerView(self)) {
        return XPAdjustedAccountSPNItemSize(self, cv, ip, size);
    }
    return size;
}

static IMP orig_SPNNew_insetForSection = NULL;
static UIEdgeInsets hook_SPNNew_insetForSection(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSInteger section) {
    if (section > 0 && XPIsAccountSPNContainerView(self)) {
        return UIEdgeInsetsZero;
    }
    UIEdgeInsets inset = ((UIEdgeInsets (*)(id, SEL, id, id, NSInteger))orig_SPNNew_insetForSection)(self, _cmd, cv, layout, section);
    if (XPIsAccountSPNContainerView(self)) {
        return XPAdjustedAccountSPNInset(self, cv, section, inset);
    }
    return inset;
}

static IMP orig_SPNNew_headerSize = NULL;
static CGSize hook_SPNNew_headerSize(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSInteger section) {
    if (section > 0 && XPIsAccountSPNContainerView(self)) {
        return CGSizeZero;
    }
    return orig_SPNNew_headerSize
        ? ((CGSize (*)(id, SEL, id, id, NSInteger))orig_SPNNew_headerSize)(self, _cmd, cv, layout, section)
        : CGSizeZero;
}

static IMP orig_SPNNew_footerSize = NULL;
static CGSize hook_SPNNew_footerSize(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSInteger section) {
    if (section > 0 && XPIsAccountSPNContainerView(self)) {
        return CGSizeZero;
    }
    return orig_SPNNew_footerSize
        ? ((CGSize (*)(id, SEL, id, id, NSInteger))orig_SPNNew_footerSize)(self, _cmd, cv, layout, section)
        : CGSizeZero;
}

static IMP orig_SPNNew_minInterSpacing = NULL;
static CGFloat hook_SPNNew_minInterSpacing(id self, SEL _cmd, UICollectionView *cv, UICollectionViewLayout *layout, NSInteger section) {
    CGFloat spacing = ((CGFloat (*)(id, SEL, id, id, NSInteger))orig_SPNNew_minInterSpacing)(self, _cmd, cv, layout, section);
    if (section == 0 && XPIsAccountSPNContainerView(self)) {
        NSMutableIndexSet *blocked = XPBlockedAccountSec0Rows(self, NO);
        if (blocked.count > 0) {
            return 0.0;
        }
    }
    return spacing;
}

static IMP orig_SPNNew_cellForItem = NULL;
static UICollectionViewCell *hook_SPNNew_cellForItem(id self, SEL _cmd, UICollectionView *cv, NSIndexPath *ip) {
    UICollectionViewCell *cell = ((UICollectionViewCell *(*)(id, SEL, id, id))orig_SPNNew_cellForItem)(self, _cmd, cv, ip);
    if (!cell) return cell;

    if (XPIsAccountSPNContainerView(self)) {
        if (ip && ip.section == 0 && ip.item >= 0) {
            NSMutableIndexSet *blocked = XPBlockedAccountSec0Rows(self, YES);
            BOOL shouldHide = XPShouldHideAccountSection0Cell(cell);
            if (shouldHide) {
                cell.hidden = YES;
                cell.alpha = 0.0;
                cell.contentView.hidden = YES;
                cell.userInteractionEnabled = NO;
                cell.clipsToBounds = YES;
                BOOL newlyAdded = ![blocked containsIndex:(NSUInteger)ip.item];
                [blocked addIndex:(NSUInteger)ip.item];
                if (newlyAdded || cell.bounds.size.height > 1.0) {
                    XPScheduleSPNLayoutInvalidation(cv);
                }
                return cell;
            }
            if ([blocked containsIndex:(NSUInteger)ip.item]) {
                [blocked removeIndex:(NSUInteger)ip.item];
                XPScheduleSPNLayoutInvalidation(cv);
            }
        }
        cell.hidden = NO;
        cell.alpha = 1.0;
        cell.contentView.hidden = NO;
        cell.userInteractionEnabled = YES;
        XPStyleAccountSPNCell(self, cv, cell, ip);
    } else if ([cell.reuseIdentifier containsString:@"MyCommunity"]) {
        cell.hidden = YES;
        cell.contentView.hidden = YES;
    } else {
        cell.hidden = NO;
        cell.alpha = 1.0;
        cell.contentView.hidden = NO;
        cell.userInteractionEnabled = YES;
    }
    return cell;
}

static IMP orig_SPNNew_willDisplayCell = NULL;
static void hook_SPNNew_willDisplayCell(id self, SEL _cmd, UICollectionView *cv, UICollectionViewCell *cell, NSIndexPath *ip) {
    if (cell && ip && ip.section == 0 && ip.item >= 0 && XPIsAccountSPNContainerView(self)) {
        NSMutableIndexSet *blocked = XPBlockedAccountSec0Rows(self, YES);
        BOOL shouldHide = [blocked containsIndex:(NSUInteger)ip.item] || XPShouldHideAccountSection0Cell(cell);
        if (shouldHide) {
            cell.hidden = YES;
            cell.alpha = 0.0;
            cell.contentView.hidden = YES;
            cell.userInteractionEnabled = NO;
            cell.clipsToBounds = YES;
            BOOL newlyAdded = ![blocked containsIndex:(NSUInteger)ip.item];
            [blocked addIndex:(NSUInteger)ip.item];
            if (newlyAdded || cell.bounds.size.height > 1.0) {
                XPScheduleSPNLayoutInvalidation(cv);
            }
            return;
        }
        cell.hidden = NO;
        cell.alpha = 1.0;
        cell.contentView.hidden = NO;
        cell.userInteractionEnabled = YES;
        XPStyleAccountSPNCell(self, cv, cell, ip);
    }
    ((void (*)(id, SEL, id, id, id))orig_SPNNew_willDisplayCell)(self, _cmd, cv, cell, ip);
}

static IMP orig_SPN_heightForRow = NULL;
static CGFloat hook_SPN_heightForRow(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {
    NSMutableSet<NSIndexPath *> *blocked = XPBlockedRowsForContainer(self, NO);
    if (blocked && [blocked containsObject:ip]) {
        return 0.01;
    }
    return ((CGFloat (*)(id, SEL, id, id))orig_SPN_heightForRow)(self, _cmd, tv, ip);
}

static IMP orig_SPN_cellForRow = NULL;
static UITableViewCell *hook_SPN_cellForRow(id self, SEL _cmd, UITableView *tv, NSIndexPath *ip) {
    UITableViewCell *cell = ((UITableViewCell *(*)(id, SEL, id, id))orig_SPN_cellForRow)(self, _cmd, tv, ip);
    BOOL shouldHide = (ip && ip.section == 0 && XPIsAccountSPNContainerView(self))
        ? XPShouldHideAccountSection0Cell(cell)
        : [cell.reuseIdentifier containsString:@"MyCommunity"];
    if (shouldHide) {
        cell.hidden = YES;
        cell.alpha = 0.0;
        cell.contentView.hidden = YES;
        cell.clipsToBounds = YES;
        NSMutableSet<NSIndexPath *> *blocked = XPBlockedRowsForContainer(self, YES);
        BOOL newlyDetected = ![blocked containsObject:ip];
        if (newlyDetected || cell.bounds.size.height > 1.0) {
            [blocked addObject:ip];
            __weak UITableView *weakTV = tv;
            dispatch_async(dispatch_get_main_queue(), ^{
                UITableView *strongTV = weakTV;
                if (!strongTV) return;
                [strongTV beginUpdates];
                [strongTV endUpdates];
            });
        }
    } else if (cell) {
        cell.hidden = NO;
        cell.alpha = 1.0;
        cell.contentView.hidden = NO;
    }
    return cell;
}

static IMP orig_HomePoplayer_arg = NULL;
static void hook_HomePoplayer_arg(id self, SEL _cmd, id arg) {
    (void)orig_HomePoplayer_arg;
    (void)arg;
}

static IMP orig_HomePoplayer_show = NULL;
static void hook_HomePoplayer_show(id self, SEL _cmd, NSUInteger arg) {
    (void)orig_HomePoplayer_show;
    (void)arg;
}

static IMP orig_HomePoplayer_noop = NULL;
static void hook_HomePoplayer_noop(id self, SEL _cmd) {
    (void)orig_HomePoplayer_noop;
}

static IMP orig_PopLayerAdapter_canSend = NULL;
static BOOL hook_PopLayerAdapter_canSend(id self, SEL _cmd, id eventObj) {
    (void)self; (void)_cmd;
    NSString *desc = [[eventObj description] lowercaseString] ?: @"";
    NSArray<NSString *> *coreWhitelist = @[
        @"login", @"auth", @"pay", @"cashier", @"order", @"verify",
        @"security", @"risk", @"trade", @"chat", @"publish", @"address",
        @"policy", @"privacy", @"agreement", @"protocol", @"upgrade"
    ];
    for (NSString *ok in coreWhitelist) {
        if ([desc containsString:ok]) {
            return ((BOOL (*)(id, SEL, id))orig_PopLayerAdapter_canSend)(self, _cmd, eventObj);
        }
    }
    NSArray<NSString *> *adKeywords = @[
        @"advert", @"adslot", @"adinfo", @"adtype", @"ad_card", @"ad_pop",
        @"fish_ad", @"splash_ad", @"feed_ad", @"mamaad", @"alimama",
        @"promo", @"benefit", @"hongbao", @"redpacket", @"lottery",
        @"game", @"guide_ad", @"floating", @"splash", @"munion",
        @"welfare", @"coupon", @"pop_activity"
    ];
    for (NSString *bad in adKeywords) {
        if ([desc containsString:bad]) return NO;
    }
    return ((BOOL (*)(id, SEL, id))orig_PopLayerAdapter_canSend)(self, _cmd, eventObj);
}

// ---------------------------------------------------------------------------
// Hook Installer
// ---------------------------------------------------------------------------
void XPInstallAdBlockerHooks(void) {
    // 1. Splash Ads & XAD Config Switches
    Class fmCommonCfg = objc_getClass("FMCommonConfig");
    XPHookClass(fmCommonCfg, NSSelectorFromString(@"getXADSwitch"), (IMP)hook_FMCommonConfig_retNO, &orig_FMCommonConfig_getXADSwitch);
    XPHookClass(fmCommonCfg, NSSelectorFromString(@"getXADShowSwitch"), (IMP)hook_FMCommonConfig_retNO, &orig_FMCommonConfig_getXADShowSwitch);

    XPHookInstance(objc_getClass("FishSplashAdLaunchTask"), NSSelectorFromString(@"homePageDidFinishLaunchingWithConfiguration:"), (IMP)hook_FishSplashTask_launch, &orig_FishSplashTask_launch);

    Class fmSplash = objc_getClass("FMSplashModule");
    XPHookInstance(fmSplash, NSSelectorFromString(@"isADShowing"), (IMP)hook_FMSplash_isShowing, &orig_FMSplash_isShowing);
    XPHookInstance(fmSplash, NSSelectorFromString(@"savePreviewWithQuery:"), (IMP)hook_FMSplash_retNO_arg, &orig_FMSplash_retNO_arg);
    XPHookInstance(fmSplash, NSSelectorFromString(@"consumePreviewIfNeeded"), (IMP)hook_FMSplash_retNO, &orig_FMSplash_retNO);
    XPHookInstance(fmSplash, NSSelectorFromString(@"loadAd"), (IMP)hook_FMSplash_loadAd, &orig_FMSplash_loadAd);
    XPHookInstance(fmSplash, NSSelectorFromString(@"showSplashView"), (IMP)hook_FMSplash_showSplash, &orig_FMSplash_showSplash);
    XPHookInstance(fmSplash, NSSelectorFromString(@"showToCSplashAd:"), (IMP)hook_FMSplash_showToC, &orig_FMSplash_showToC);
    XPHookInstance(fmSplash, NSSelectorFromString(@"applicationDidBecomeActive:"), (IMP)hook_FMSplash_didBecomeActive, &orig_FMSplash_didBecomeActive);

    Class fishSplashLoader = objc_getClass("_TtC6FishAd18FishSplashAdLoader");
    for (NSString *selStr in @[@"loadAd", @"handleRealTimeAd", @"handleAdPlusAd", @"handleYlhAd", @"handleCsjAd", @"handleToCAd", @"handleRealTimeMamaAd"]) {
        XPHookInstance(fishSplashLoader, NSSelectorFromString(selStr), (IMP)hook_FishSplashLoader_finish, &orig_FishSplashLoader_noop);
    }

    XPHookInstance(objc_getClass("_TtC6FishAd19FishSplashAdManager"), NSSelectorFromString(@"setup"), (IMP)hook_FishSplashMgr_setup, &orig_FishSplashMgr_setup);

    Class xAdSplash = objc_getClass("XAdSplashManager");
    XPHookInstance(xAdSplash, NSSelectorFromString(@"didFinishLaunching"), (IMP)hook_XAdSplash_noop, &orig_XAdSplash_noop);
    XPHookInstance(xAdSplash, NSSelectorFromString(@"didEnterForeground"), (IMP)hook_XAdSplash_noop, &orig_XAdSplash_noop);
    XPHookInstance(xAdSplash, NSSelectorFromString(@"getRealTimeAd:"), (IMP)hook_XAdSplash_retNil, &orig_XAdSplash_retNil);
    XPHookInstance(xAdSplash, NSSelectorFromString(@"isValidBid:"), (IMP)hook_XAdSplash_retNO, &orig_XAdSplash_retNO);
    XPHookInstance(xAdSplash, NSSelectorFromString(@"isValidFormat:"), (IMP)hook_XAdSplash_retNO, &orig_XAdSplash_retNO);

    Class ftSplash = objc_getClass("FTSplashAd");
    XPHookInstance(ftSplash, NSSelectorFromString(@"loadAndShowSplashViewInRootViewController:"), (IMP)hook_FTSplash_loadAndShow, &orig_FTSplash_loadAndShow);
    XPHookInstance(ftSplash, NSSelectorFromString(@"showSplashViewInRootViewController:"), (IMP)hook_FTSplash_loadAndShow, &orig_FTSplash_loadAndShow);
    XPHookInstance(ftSplash, NSSelectorFromString(@"loadAdData"), (IMP)hook_FTSplash_loadData, &orig_FTSplash_loadData);

    // 2. Third-Party SDKs
    Class thirdSdk = objc_getClass("_TtC6FishAd26FishAdThirdPartySdkManager");
    XPHookInstance(thirdSdk, NSSelectorFromString(@"setupGDTAdSDKWithCompletion:"), (IMP)hook_FishThirdParty_setup, &orig_FishThirdParty_setup);
    XPHookInstance(thirdSdk, NSSelectorFromString(@"setupBUAdSDKWithCompletion:"), (IMP)hook_FishThirdParty_setup, &orig_FishThirdParty_setup);

    Class buMgr = objc_getClass("BUAdSDKManager");
    XPHookClass(buMgr, NSSelectorFromString(@"startWithAsyncCompletionHandler:"), (IMP)hook_BUAd_start, &orig_BUAd_start);
    XPHookClass(buMgr, NSSelectorFromString(@"startWithSyncCompletionHandler:"), (IMP)hook_BUAd_start, &orig_BUAd_start);

    Class abuMgr = objc_getClass("ABUAdSDKManager");
    XPHookClass(abuMgr, NSSelectorFromString(@"setup"), (IMP)hook_ABU_noop, &orig_ABU_noop);
    XPHookClass(abuMgr, NSSelectorFromString(@"initSDKWithAppId:config:"), (IMP)hook_ABU_init2, &orig_ABU_init2);
    XPHookClass(abuMgr, NSSelectorFromString(@"initSDKWithAppId:config:asyncCompletionHandler:"), (IMP)hook_ABU_init3, &orig_ABU_init3);
    XPHookInstance(abuMgr, NSSelectorFromString(@"registerAppID:"), (IMP)hook_ABU_argNoop, &orig_ABU_argNoop);
    XPHookInstance(abuMgr, NSSelectorFromString(@"setupAdnSDKWithConfig:complete:"), (IMP)hook_ABU_setupAdn, &orig_ABU_setupAdn);

    Class gdtCfg = objc_getClass("GDTSDKConfig");
    XPHookClass(gdtCfg, NSSelectorFromString(@"initWithAppId:"), (IMP)hook_GDT_boolArg, &orig_GDT_boolArg);
    XPHookClass(gdtCfg, NSSelectorFromString(@"registerAppId:"), (IMP)hook_GDT_boolArg, &orig_GDT_boolArg);
    XPHookClass(gdtCfg, NSSelectorFromString(@"startWithCompletionHandler:"), (IMP)hook_GDT_start, &orig_GDT_start);

    XPHookClass(objc_getClass("KSAdSDKManager"), NSSelectorFromString(@"initWithTime:"), (IMP)hook_KS_noopArg, &orig_KS_noopArg);
    XPHookInstance(objc_getClass("KSFeedAdsManager"), NSSelectorFromString(@"loadAdDataWithCount:"), (IMP)hook_KS_loadFeed, &orig_KS_loadFeed);
    Class ksSplash = objc_getClass("KSSplashAdView");
    XPHookInstance(ksSplash, NSSelectorFromString(@"loadAdData"), (IMP)hook_KS_splashNoop, &orig_KS_splashNoop);
    XPHookInstance(ksSplash, NSSelectorFromString(@"showInView:"), (IMP)hook_KS_noopArg, &orig_KS_noopArg);

    XPHookInstance(objc_getClass("BaiduMobAdSetting"), NSSelectorFromString(@"startSDK"), (IMP)hook_Baidu_start, &orig_Baidu_start);

    Class beiziMgr = objc_getClass("BeiZiSDKManager");
    XPHookClass(beiziMgr, NSSelectorFromString(@"configureWithApplicationID:"), (IMP)hook_BeiZi_cfg1, &orig_BeiZi_cfg1);
    XPHookClass(beiziMgr, NSSelectorFromString(@"configureWithApplicationID:results:"), (IMP)hook_BeiZi_cfg2, &orig_BeiZi_cfg2);
    XPHookClass(beiziMgr, NSSelectorFromString(@"configureWithApplicationID:mustResults:"), (IMP)hook_BeiZi_cfg2, &orig_BeiZi_cfg2);

    XPHookClass(objc_getClass("IFLYAdSDK"), NSSelectorFromString(@"getSdkTokenWithAdUnitId:error:"), (IMP)hook_IFLY_token, &orig_IFLY_token);

    // 3. Reward Ads, FishAds, Floating Ball, Munion
    Class fmFishAds = objc_getClass("FMFishAdsModule");
    XPHookInstance(fmFishAds, @selector(application:didFinishLaunchingWithOptions:), (IMP)hook_FMFishAdsModule_launch, &orig_FMFishAdsModule_launch);
    XPHookInstance(fmFishAds, NSSelectorFromString(@"openCsjMallWithAdPositionCode:scenarioId:sourceType:backupURL:fromViewController:completion:"), (IMP)hook_FMFishAdsModule_mall, &orig_FMFishAdsModule_mall);

    XPHookInstance(objc_getClass("FMFishAdsManager"), NSSelectorFromString(@"loadGameRewardVideoAdWithUrlString:fromViewController:eventHandler:"), (IMP)hook_FMFishAdsMgr_loadReward, &orig_FMFishAdsMgr_loadReward);
    XPHookInstance(objc_getClass("_TtC6FishAd18FishRewardAdLoader"), NSSelectorFromString(@"loadAd"), (IMP)hook_FishReward_loadAd, &orig_FishReward_loadAd);

    XPHookInstance(objc_getClass("FJSWFishAgentFloatingBallModule"), NSSelectorFromString(@"onInvokeMethod:params:callback:"), (IMP)hook_FloatingBall_invoke, &orig_FloatingBall_invoke);

    Class dxFloat = objc_getClass("DXFishAgentFloatingBallWidgetNode");
    XPHookInstance(dxFloat, NSSelectorFromString(@"onCreateView"), (IMP)hook_DXFloatingBall_createView, &orig_DXFloatingBall_createView);
    XPHookInstance(dxFloat, NSSelectorFromString(@"onRenderView:"), (IMP)hook_DXFloatingBall_render, &orig_DXFloatingBall_render);
    XPHookInstance(dxFloat, NSSelectorFromString(@"updateFishAgentFloatingBallConfig:"), (IMP)hook_DXFloatingBall_boolArg, &orig_DXFloatingBall_boolArg);
    XPHookInstance(dxFloat, NSSelectorFromString(@"updateFishAgentFloatingBallData:"), (IMP)hook_DXFloatingBall_boolArg, &orig_DXFloatingBall_boolArg);

    XPHookInstance(objc_getClass("MunionInitLaunch"), NSSelectorFromString(@"homePageDidFinishLaunchingWithConfiguration:"), (IMP)hook_MunionInit_launch, &orig_MunionInit_launch);
    Class munion = objc_getClass("Munion");
    XPHookClass(munion, NSSelectorFromString(@"munionWakeUpByUrl:appName:"), (IMP)hook_Munion_retNil2, &orig_Munion_retNil2);
    XPHookClass(munion, NSSelectorFromString(@"handleADUrl:"), (IMP)hook_Munion_retNil1, &orig_Munion_retNil1);
    XPHookClass(munion, NSSelectorFromString(@"handleADUrl:isOpenPage:"), (IMP)hook_Munion_retNilBool, &orig_Munion_retNilBool);
    XPHookClass(munion, NSSelectorFromString(@"handleO2OAdUrl:"), (IMP)hook_Munion_retNil1, &orig_Munion_retNil1);
    XPHookClass(munion, NSSelectorFromString(@"handleO2OAdUrl:isOpenPage:"), (IMP)hook_Munion_retNilBool, &orig_Munion_retNilBool);

    // 4. Feed Ads & Marketing Popups
    Class insertHandle = objc_getClass("FMHomeFeedsInsertHandle");
    XPHookInstance(insertHandle, NSSelectorFromString(@"needHandlerRemoteEvent:engine:"), (IMP)hook_FeedsInsert_need, &orig_FeedsInsert_need);
    XPHookInstance(insertHandle, NSSelectorFromString(@"handler:engine:"), (IMP)hook_FeedsInsert_handler, &orig_FeedsInsert_handler);

    Class awesomeCell = objc_getClass("FMHomeAwesomeCardCell");
    XPHookInstance(awesomeCell, NSSelectorFromString(@"mamaAdIDForBean:"), (IMP)hook_AwesomeCell_mamaAdID, &orig_AwesomeCell_mamaAdID);
    XPHookInstance(awesomeCell, NSSelectorFromString(@"bindBean:atIndexPath:"), (IMP)hook_AwesomeCell_bindBean, &orig_AwesomeCell_bindBean);
    XPHookClass(awesomeCell, NSSelectorFromString(@"sizeForComponent:atIndexPath:"), (IMP)hook_AwesomeCell_sizeForComp, &orig_AwesomeCell_sizeForComp);

    Class homeDXCell = objc_getClass("FMHomeDXCell");
    XPHookClass(homeDXCell, NSSelectorFromString(@"sizeForModel:withDXEngine:indexPath:"), (IMP)hook_HomeDXCell_sizeForModel, &orig_HomeDXCell_sizeForModel);
    XPHookClass(homeDXCell, NSSelectorFromString(@"sizeForComponent:withIndexPath:"), (IMP)hook_HomeDXCell_sizeForComp, &orig_HomeDXCell_sizeForComp);
    XPHookInstance(homeDXCell, NSSelectorFromString(@"bindComponent:withIndexPath:"), (IMP)hook_HomeDXCell_bindComp, &orig_HomeDXCell_bindComp);
    XPHookInstance(homeDXCell, NSSelectorFromString(@"bindModel:withDXEngine:indexPath:"), (IMP)hook_HomeDXCell_bindModel, &orig_HomeDXCell_bindModel);

    Class collAdapter = objc_getClass("FMCollectionViewAdapter");
    XPHookInstance(collAdapter, NSSelectorFromString(@"addItem:"), (IMP)hook_FMCollAdapter_addItem, &orig_FMCollAdapter_addItem);
    XPHookInstance(collAdapter, NSSelectorFromString(@"addItem:forSection:"), (IMP)hook_FMCollAdapter_addItemForSection, &orig_FMCollAdapter_addItemForSection);
    XPHookInstance(collAdapter, NSSelectorFromString(@"addItemList:"), (IMP)hook_FMCollAdapter_addItemList, &orig_FMCollAdapter_addItemList);
    XPHookInstance(collAdapter, NSSelectorFromString(@"addItemList:forSection:"), (IMP)hook_FMCollAdapter_addItemListForSection, &orig_FMCollAdapter_addItemListForSection);
    XPHookInstance(collAdapter, NSSelectorFromString(@"insertItem:atIndexPath:"), (IMP)hook_FMCollAdapter_insertItem, &orig_FMCollAdapter_insertItem);
    XPHookInstance(collAdapter, NSSelectorFromString(@"insertItemList:atIndexPath:"), (IMP)hook_FMCollAdapter_insertItemList, &orig_FMCollAdapter_insertItemList);
    XPHookInstance(collAdapter, NSSelectorFromString(@"replaceItem:atIndexPath:"), (IMP)hook_FMCollAdapter_replaceItem, &orig_FMCollAdapter_replaceItem);
    XPHookInstance(collAdapter, NSSelectorFromString(@"collectionView:layout:sizeForItemAtIndexPath:"), (IMP)hook_FMCollAdapter_sizeForItem, &orig_FMCollAdapter_sizeForItem);

    Class nativeAdapter = objc_getClass("FMHomeTabNativePageAdapter");
    XPHookInstance(nativeAdapter, NSSelectorFromString(@"addItemList:forSection:"), (IMP)hook_HomeNativeAdapter_addItems, &orig_HomeNativeAdapter_addItems);
    XPHookInstance(nativeAdapter, NSSelectorFromString(@"addItemListAtIndex:forSection:startIndex:"), (IMP)hook_HomeNativeAdapter_addItemsAtIdx, &orig_HomeNativeAdapter_addItemsAtIdx);
    XPHookInstance(nativeAdapter, NSSelectorFromString(@"collectionView:layout:sizeForItemAtIndexPath:"), (IMP)hook_HomeNativeAdapter_sizeForItem, &orig_HomeNativeAdapter_sizeForItem);

    Class style1Adapter = objc_getClass("FMHomeTabStyle1PageAdapter");
    XPHookInstance(style1Adapter, NSSelectorFromString(@"collectionView:layout:sizeForItemAtIndexPath:"), (IMP)hook_Style1Adapter_sizeForItem, &orig_Style1Adapter_sizeForItem);

    Class fy26InnerAdapter = objc_getClass("_TtC8IFMatrix28FY26HomeInnerPageViewAdapter");
    XPHookInstance(fy26InnerAdapter, NSSelectorFromString(@"addItemList:forSection:"), (IMP)hook_FY26InnerAdapter_addItemsForSection, &orig_FY26InnerAdapter_addItemsForSection);
    XPHookInstance(fy26InnerAdapter, NSSelectorFromString(@"collectionView:layout:sizeForItemAtIndexPath:"), (IMP)hook_FY26InnerAdapter_sizeForItem, &orig_FY26InnerAdapter_sizeForItem);

    Class fy26CrowdAdapter = objc_getClass("_TtC8IFMatrix28FY26HomeCrowdPageViewAdapter");
    XPHookInstance(fy26CrowdAdapter, NSSelectorFromString(@"addItemList:forSection:"), (IMP)hook_FY26CrowdAdapter_addItemsForSection, &orig_FY26CrowdAdapter_addItemsForSection);
    XPHookInstance(fy26CrowdAdapter, NSSelectorFromString(@"collectionView:layout:sizeForItemAtIndexPath:"), (IMP)hook_FY26CrowdAdapter_sizeForItem, &orig_FY26CrowdAdapter_sizeForItem);

    // 5. "我的" Promo/Recycle/5-Icon/Community Filtering & Centered iPad Coordination
    Class myCommView = objc_getClass("_TtC8IFMatrix15MyCommunityView");
    XPHookInstance(myCommView, @selector(collectionView:numberOfItemsInSection:), (IMP)hook_MyCommunity_numItems, &orig_MyCommunity_numItems);
    XPHookInstance(myCommView, @selector(layoutSubviews), (IMP)hook_MyCommunity_layoutSubviews, &orig_MyCommunity_layoutSubviews);

    Class spnNew = objc_getClass("_TtC8IFMatrix15SPNNewContainer");
    XPHookInstance([UICollectionView class], @selector(reloadData), (IMP)hook_CV_reloadData_ad, &orig_CV_reloadData_ad);
    XPHookInstance(spnNew, @selector(collectionView:numberOfItemsInSection:), (IMP)hook_SPNNew_numItems, &orig_SPNNew_numItems);
    XPHookInstance(spnNew, @selector(collectionView:layout:sizeForItemAtIndexPath:), (IMP)hook_SPNNew_sizeForItem, &orig_SPNNew_sizeForItem);
    XPHookInstance(spnNew, @selector(collectionView:layout:insetForSectionAtIndex:), (IMP)hook_SPNNew_insetForSection, &orig_SPNNew_insetForSection);
    XPHookInstance(spnNew, @selector(collectionView:layout:referenceSizeForHeaderInSection:), (IMP)hook_SPNNew_headerSize, &orig_SPNNew_headerSize);
    XPHookInstance(spnNew, @selector(collectionView:layout:referenceSizeForFooterInSection:), (IMP)hook_SPNNew_footerSize, &orig_SPNNew_footerSize);
    XPHookInstance(spnNew, @selector(collectionView:layout:minimumInteritemSpacingForSectionAtIndex:), (IMP)hook_SPNNew_minInterSpacing, &orig_SPNNew_minInterSpacing);
    XPHookInstance(spnNew, @selector(collectionView:cellForItemAtIndexPath:), (IMP)hook_SPNNew_cellForItem, &orig_SPNNew_cellForItem);
    XPHookInstance(spnNew, @selector(collectionView:willDisplayCell:forItemAtIndexPath:), (IMP)hook_SPNNew_willDisplayCell, &orig_SPNNew_willDisplayCell);

    Class spnLegacy = objc_getClass("_TtC8IFMatrix12SPNContainer");
    XPHookInstance(spnLegacy, @selector(tableView:heightForRowAtIndexPath:), (IMP)hook_SPN_heightForRow, &orig_SPN_heightForRow);
    XPHookInstance(spnLegacy, @selector(tableView:cellForRowAtIndexPath:), (IMP)hook_SPN_cellForRow, &orig_SPN_cellForRow);

    Class homePop = objc_getClass("FMHomePoplayer");
    XPHookInstance(homePop, NSSelectorFromString(@"dailyPoplayerCheck:"), (IMP)hook_HomePoplayer_arg, &orig_HomePoplayer_arg);
    XPHookInstance(homePop, NSSelectorFromString(@"showPoplayer:"), (IMP)hook_HomePoplayer_show, &orig_HomePoplayer_show);
    XPHookInstance(homePop, NSSelectorFromString(@"doNewGuideInfoLogic"), (IMP)hook_HomePoplayer_noop, &orig_HomePoplayer_noop);

    Class popAdapter = objc_getClass("FMPopLayerAdapter");
    XPHookClass(popAdapter, NSSelectorFromString(@"canSendPopLayerNotification:"), (IMP)hook_PopLayerAdapter_canSend, &orig_PopLayerAdapter_canSend);

    XPLog(@"Ad blocker hooks installed.");
}
