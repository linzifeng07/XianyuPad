#ifndef XIANYU_PAD_COMMON_H
#define XIANYU_PAD_COMMON_H

#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <dlfcn.h>
#include <os/lock.h>
#include <string.h>

#define XPLog(fmt, ...) NSLog(@"[XianyuPad] " fmt, ##__VA_ARGS__)

static inline void XPHookInstance(Class cls, SEL sel, IMP newIMP, IMP *outOrig) {
    if (!cls || !sel || !newIMP || !outOrig) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    const char *types = method_getTypeEncoding(m);
    if (class_addMethod(cls, sel, newIMP, types)) {
        *outOrig = method_getImplementation(m);
    } else {
        *outOrig = method_setImplementation(m, newIMP);
    }
}

static inline void XPHookClass(Class cls, SEL sel, IMP newIMP, IMP *outOrig) {
    if (!cls) return;
    Class meta = object_getClass((id)cls);
    XPHookInstance(meta, sel, newIMP, outOrig);
}

// Thread-safe cached window bounds updated on the main thread
void XPUpdateCachedWindowBounds(CGRect bounds);
CGRect XPGetCachedWindowBounds(BOOL *outHasBounds);

static inline UIWindowScene *XPActiveWindowScene(void) {
    if (!NSThread.isMainThread) return nil;
    if (@available(iOS 13.0, *)) {
        NSSet<UIScene *> *scenes = UIApplication.sharedApplication.connectedScenes;
        UIWindowScene *fallback = nil;
        for (UIScene *s in scenes) {
            if (![s isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)s;
            if (ws.activationState == UISceneActivationStateForegroundActive) {
                return ws;
            }
            if (!fallback) fallback = ws;
        }
        return fallback;
    }
    return nil;
}

static inline BOOL XPIsPadDevice(void) {
    static BOOL isPad = NO;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        isPad = ([UIDevice currentDevice].userInterfaceIdiom == UIUserInterfaceIdiomPad);
    });
    return isPad;
}

static inline UIWindow *XPActiveKeyWindow(void) {
    if (!NSThread.isMainThread) return nil;
    UIWindowScene *ws = XPActiveWindowScene();
    if (ws) {
        for (UIWindow *w in ws.windows) {
            if (w.isKeyWindow && w.bounds.size.width > 100.0 && w.bounds.size.height > 100.0) {
                XPUpdateCachedWindowBounds(CGRectMake(0, 0, w.bounds.size.width, w.bounds.size.height));
                return w;
            }
        }
        for (UIWindow *w in ws.windows) {
            if (!w.isHidden && w.windowLevel == UIWindowLevelNormal &&
                w.bounds.size.width > 100.0 && w.bounds.size.height > 100.0) {
                XPUpdateCachedWindowBounds(CGRectMake(0, 0, w.bounds.size.width, w.bounds.size.height));
                return w;
            }
        }
        if (ws.windows.firstObject && ws.windows.firstObject.bounds.size.width > 100.0) {
            CGRect b = ws.windows.firstObject.bounds;
            XPUpdateCachedWindowBounds(CGRectMake(0, 0, b.size.width, b.size.height));
            return ws.windows.firstObject;
        }
    }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    NSArray<UIWindow *> *legacyWindows = UIApplication.sharedApplication.windows;
    for (UIWindow *w in legacyWindows) {
        if (w.isKeyWindow && w.bounds.size.width > 100.0 && w.bounds.size.height > 100.0) {
            XPUpdateCachedWindowBounds(CGRectMake(0, 0, w.bounds.size.width, w.bounds.size.height));
            return w;
        }
    }
    for (UIWindow *w in legacyWindows) {
        if (!w.isHidden && w.windowLevel == UIWindowLevelNormal &&
            w.bounds.size.width > 100.0 && w.bounds.size.height > 100.0) {
            XPUpdateCachedWindowBounds(CGRectMake(0, 0, w.bounds.size.width, w.bounds.size.height));
            return w;
        }
    }
#pragma clang diagnostic pop
    return nil;
}

static inline CGRect XPActiveWindowBounds(BOOL *outFound) {
    if (NSThread.isMainThread) {
        UIWindow *w = XPActiveKeyWindow();
        if (w && w.bounds.size.width > 100.0 && w.bounds.size.height > 100.0) {
            if (outFound) *outFound = YES;
            return CGRectMake(0, 0, w.bounds.size.width, w.bounds.size.height);
        }
        UIWindowScene *ws = XPActiveWindowScene();
        if (ws) {
            CGRect b = ws.coordinateSpace.bounds;
            if (b.size.width > 100.0 && b.size.height > 100.0) {
                CGRect norm = CGRectMake(0, 0, b.size.width, b.size.height);
                XPUpdateCachedWindowBounds(norm);
                if (outFound) *outFound = YES;
                return norm;
            }
        }
        if (outFound) *outFound = NO;
        return CGRectZero;
    }
    return XPGetCachedWindowBounds(outFound);
}

static inline CGSize XPActiveWindowSize(void) {
    BOOL found = NO;
    CGRect b = XPActiveWindowBounds(&found);
    if (found) return b.size;
    if (NSThread.isMainThread) {
        CGRect sb = [UIScreen mainScreen].bounds;
        if (sb.size.width > 100.0 && sb.size.height > 100.0) {
            return sb.size;
        }
    }
    return CGSizeMake(768.0, 1024.0);
}

static inline NSUInteger XPColumnCountForWidth(CGFloat width) {
    if (width < 540.0) return 2;
    if (width < 900.0) return 3;
    return 4;
}

static inline BOOL XPIsWideSplitWidth(CGFloat width) {
    return width >= 860.0;
}

static inline CGFloat XPAccountCenteredCardWidth(CGFloat containerWidth) {
    if (containerWidth > 820.0) {
        CGFloat w = containerWidth - 64.0;
        if (w > 760.0) w = 760.0;
        return floor(w);
    }
    return containerWidth;
}

BOOL XPIsAccountSPNContainerView(id view);
UIEdgeInsets XPAdjustedAccountSPNInset(id container, UICollectionView *cv, NSInteger section, UIEdgeInsets origInset);
CGSize XPAdjustedAccountSPNItemSize(id container, UICollectionView *cv, NSIndexPath *ip, CGSize origSize);
void XPStyleAccountSPNCell(id container, UICollectionView *cv, UICollectionViewCell *cell, NSIndexPath *ip);

void XPInstallStageManagerLayoutHooks(void);
void XPInstallAdBlockerHooks(void);

#endif
