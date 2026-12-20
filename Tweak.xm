// LSTicker — 横屏通知弹幕（游戏版）
// 重建自 LSTicker.dylib beta10，已修复若干稳定性与准入判断问题。
// 目标：iOS 15.0 – 17.x / SpringBoard / rootless + roothide

#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <notify.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#pragma mark - 日志

#define LST_LOG_PATH @"/var/mobile/Library/Logs/LSTicker.log"

static void LSTLog(NSString *fmt, ...) {
    va_list args; va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);

    NSString *line = [NSString stringWithFormat:@"[%@] %@\n",
                      [[NSDate date] description], msg];
    @try {
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:@"/var/mobile/Library/Logs"
      withIntermediateDirectories:YES attributes:nil error:NULL];
        NSDictionary *attr = [fm attributesOfItemAtPath:LST_LOG_PATH error:NULL];
        if (attr && [attr fileSize] > 512 * 1024) {
            [fm removeItemAtPath:LST_LOG_PATH error:NULL];
        }
        if (![fm fileExistsAtPath:LST_LOG_PATH]) {
            [fm createFileAtPath:LST_LOG_PATH contents:nil attributes:nil];
        }
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:LST_LOG_PATH];
        if (fh) {
            [fh seekToEndOfFile];
            [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        }
    } @catch (__unused NSException *e) {}
    NSLog(@"[LSTicker] %@", msg);
}

#pragma mark - 配置


#define LST_DOMAIN CFSTR("io.minis.landticker")
#define LST_PREF_CHANGED "io.minis.landticker/prefschanged"

typedef struct {
    BOOL   enabled;
    double speed;        // 弹幕速度 px/s
    double minDuration;  // 最短飞行时间 s
    double maxDuration;  // 最长飞行时间 s
    double yOffset;      // 首条弹幕的 y
    double fontSize;     // 文字字号
    double pillAlpha;    // 胶囊背景透明度
    int    maxCount;     // 同屏最多几条
    BOOL   onlyLandscape;
    BOOL   showIcon;
    BOOL   suppressBanner; // 直接用 suppressAlerts 吃掉横幅（零闪烁，激进）
    BOOL   tapToSplit;     // 点击弹幕 → 调用 TrollOpen 分屏
    int    splitBackend;   // 0=auto 1=TrollOpen 2=直接打开
    BOOL   destFilter;     // 只接管类名含 Banner 的 destination
} LSTSettings;

static LSTSettings gCfg;

static double LSTNum(CFStringRef key, double def) {
    CFPreferencesAppSynchronize(LST_DOMAIN);
    CFNumberRef n = (CFNumberRef)CFPreferencesCopyAppValue(key, LST_DOMAIN);
    if (!n) return def;
    double v = def;
    if (CFGetTypeID(n) == CFNumberGetTypeID()) CFNumberGetValue(n, kCFNumberDoubleType, &v);
    CFRelease(n);
    return v;
}

static BOOL LSTFlag(CFStringRef key, BOOL def) {
    CFPreferencesAppSynchronize(LST_DOMAIN);
    CFPropertyListRef v = CFPreferencesCopyAppValue(key, LST_DOMAIN);
    if (!v) return def;
    BOOL r = def;
    CFTypeID t = CFGetTypeID(v);
    if (t == CFBooleanGetTypeID()) {
        r = CFBooleanGetValue((CFBooleanRef)v);
    } else if (t == CFNumberGetTypeID()) {
        int i = def ? 1 : 0;
        CFNumberGetValue((CFNumberRef)v, kCFNumberIntType, &i);
        r = (i != 0);
    }
    CFRelease(v);
    return r;
}

static double LSTClamp(double v, double lo, double hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static void LSTLoadConfig(void) {
    gCfg.enabled       = LSTFlag(CFSTR("Enabled"), YES);
    gCfg.speed         = LSTClamp(LSTNum(CFSTR("Speed"),         220.0), 40.0, 900.0);
    gCfg.minDuration   = LSTClamp(LSTNum(CFSTR("MinDuration"),     3.0),  0.5, 30.0);
    gCfg.maxDuration   = LSTClamp(LSTNum(CFSTR("MaxDuration"),     5.0),  0.5, 60.0);
    if (gCfg.maxDuration < gCfg.minDuration) gCfg.maxDuration = gCfg.minDuration;
    gCfg.yOffset       = LSTClamp(LSTNum(CFSTR("YOffset"),        56.0),  0.0, 600.0);
    gCfg.fontSize      = LSTClamp(LSTNum(CFSTR("FontSize"),       13.0),  8.0,  30.0);
    gCfg.pillAlpha     = LSTClamp(LSTNum(CFSTR("PillAlpha"),      0.55),  0.0,   1.0);
    gCfg.maxCount      = (int)LSTClamp(LSTNum(CFSTR("MaxCount"),   4.0),  1.0,  10.0);
    gCfg.onlyLandscape = LSTFlag(CFSTR("OnlyLandscape"), YES);
    gCfg.showIcon      = LSTFlag(CFSTR("ShowIcon"),      YES);
    gCfg.suppressBanner= LSTFlag(CFSTR("SuppressBanner"), NO);
    gCfg.tapToSplit    = LSTFlag(CFSTR("TapToSplit"),     YES);
    gCfg.splitBackend  = (int)LSTClamp(LSTNum(CFSTR("SplitBackend"), 0.0), 0.0, 2.0);
    gCfg.destFilter    = LSTFlag(CFSTR("DestinationFilter"), NO);
}

#pragma mark - 安全调用

static inline id LSTMsg(id obj, NSString *selName) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(selName);
    if (![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

// 返回 -1 表示方法不存在 / 返回类型不符（原 beta10 的 _state 行为）
static inline NSInteger LSTInt(id obj, NSString *selName, NSInteger fallback) {
    if (!obj) return fallback;
    SEL sel = NSSelectorFromString(selName);
    if (![obj respondsToSelector:sel]) return fallback;
    return ((NSInteger (*)(id, SEL))objc_msgSend)(obj, sel);
}

static inline BOOL LSTBoolSel(id obj, NSString *selName, BOOL fallback) {
    return LSTInt(obj, selName, fallback) != 0;
}

static inline NSString *LSTStr(id obj, NSString *selName) {
    id v = LSTMsg(obj, selName);
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

#pragma mark - 环境判定

static BOOL LSTOnMainThread(void) {
    return [NSThread isMainThread];
}

static UIWindowScene *LSTActiveScene(void) {
    for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
        if (![s isKindOfClass:[UIWindowScene class]]) continue;
        if (s.activationState == UISceneActivationStateForegroundActive ||
            s.activationState == UISceneActivationStateForegroundInactive)
            return (UIWindowScene *)s;
    }
    return nil;
}

static UIInterfaceOrientation LSTOrientation(void) {
    UIApplication *app = [UIApplication sharedApplication];
    // SpringBoard 里 UIApplication 的私有方法，原版 beta10 用的就是它
    NSInteger o = LSTInt(app, @"activeInterfaceOrientation", -1);
    if (o <= 0) {
        UIWindowScene *scene = LSTActiveScene();
        if (scene) o = LSTInt(scene, @"interfaceOrientation", -1);
    }
    if (o <= 0) o = LSTInt(app, @"statusBarOrientation", -1);
    return (UIInterfaceOrientation)(o > 0 ? o : UIInterfaceOrientationUnknown);
}

static BOOL LSTIsLandscape(void) {
    UIInterfaceOrientation o = LSTOrientation();
    // 只要不是竖屏就接管（含 faceUp / unknown），比原版更宽松
    return !(o == UIInterfaceOrientationPortrait ||
             o == UIInterfaceOrientationPortraitUpsideDown);
}

static BOOL LSTIsLocked(void) {
    Class mgr = objc_getClass("SBLockScreenManager");
    if (!mgr) return NO;
    id shared = LSTMsg((id)mgr, @"sharedInstance");
    if (!shared) return NO;
    if (LSTBoolSel(shared, @"isUILocked", NO)) return YES;
    if (LSTBoolSel(shared, @"isLockScreenVisible", NO)) return YES;
    return NO;
}

static NSString *LSTKeyForRequest(id req) {
    NSString *ident = LSTStr(req, @"notificationIdentifier");
    if (!ident) ident = LSTStr(req, @"uuid");
    if (!ident) return nil;
    NSString *section = LSTStr(req, @"sectionIdentifier") ?: @"";
    return [NSString stringWithFormat:@"%@|%@", ident, section];
}

#pragma mark - 全局状态

@class LSTCard;
static void LSTHandleTap(LSTCard *card);

static UIWindow                   *gWindow = nil;
static NSMutableArray<LSTCard *>  *gCards  = nil;
static NSMutableDictionary<NSString *, NSNumber *> *gSeen = nil;
static NSMutableIndexSet          *gLanes  = nil;

#pragma mark - 弹幕卡片

@interface LSTCard : UIView
@property (nonatomic, copy)   NSString *key;
@property (nonatomic, copy)   NSString *bundleID;
@property (nonatomic, assign) NSInteger lane;
@end

@implementation LSTCard {
    UIView      *_pill;
    UIImageView *_iconView;
    UILabel     *_label;
}

- (instancetype)initWithText:(NSString *)text icon:(UIImage *)icon bundleID:(NSString *)bundleID {
    self = [super initWithFrame:CGRectZero];
    if (!self) return nil;

    UIFont *font = [UIFont systemFontOfSize:gCfg.fontSize weight:UIFontWeightSemibold];
    CGSize textSize = [text sizeWithAttributes:@{ NSFontAttributeName: font }];

    const CGFloat padH = 10.0;
    const CGFloat iconW = (gCfg.showIcon && icon) ? 26.0 : 0.0;
    const CGFloat gap   = (gCfg.showIcon && icon) ? 6.0  : 0.0;
    CGFloat h = MAX(32.0, ceil(textSize.height) + 14.0);
    CGFloat w = padH + iconW + gap + ceil(textSize.width) + padH;

    self.frame = CGRectMake(0, 0, w, h);
    self.backgroundColor = [UIColor clearColor];
    self.bundleID = bundleID;
    self.userInteractionEnabled = gCfg.tapToSplit;
    if (gCfg.tapToSplit) {
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                             action:@selector(handleTap:)];
        [self addGestureRecognizer:tap];
    }
    self.isAccessibilityElement = NO;

    _pill = [[UIView alloc] initWithFrame:self.bounds];
    _pill.backgroundColor = [UIColor colorWithWhite:0.0 alpha:gCfg.pillAlpha];
    _pill.layer.cornerRadius = h / 2.0;
    _pill.layer.masksToBounds = YES;
    _pill.userInteractionEnabled = NO;
    [self addSubview:_pill];

    CGFloat x = padH;
    if (iconW > 0) {
        _iconView = [[UIImageView alloc] initWithFrame:CGRectMake(x, (h - iconW) / 2.0, iconW, iconW)];
        _iconView.image = icon;
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.layer.cornerRadius = iconW * 0.22;
        _iconView.layer.masksToBounds = YES;
        [_pill addSubview:_iconView];
        x += iconW + gap;
    }

    _label = [[UILabel alloc] initWithFrame:CGRectMake(x, 0, ceil(textSize.width), h)];
    _label.text = text;
    _label.font = font;
    _label.textColor = [UIColor whiteColor];
    _label.textAlignment = NSTextAlignmentLeft;
    _label.numberOfLines = 1;
    _label.userInteractionEnabled = NO;
    [_pill addSubview:_label];

    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _pill.frame = self.bounds;
    _pill.layer.cornerRadius = CGRectGetHeight(self.bounds) / 2.0;
}

- (void)handleTap:(UITapGestureRecognizer *)gr {
    LSTHandleTap(self);
}

@end

// 只让"卡片本体"接收触摸，其余区域一律穿透到下层窗口，
// 这样横屏游戏时弹幕不会挡操作。
@interface LSTWindow : UIWindow
@end

@implementation LSTWindow

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (gCards.count == 0) return nil;
    for (LSTCard *c in [gCards reverseObjectEnumerator]) {
        CALayer *pl = c.layer.presentationLayer ?: c.layer;
        if (pl && CGRectContainsPoint(pl.frame, point)) {
            return c.userInteractionEnabled ? c : nil;
        }
    }
    return nil;
}

@end

#pragma mark - 弹幕管理

static void LSTOnMain(void (^block)(void)) {
    if (LSTOnMainThread()) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

static UIWindow *LSTEnsureWindow(void) {
    UIWindowScene *scene = LSTActiveScene();
    if (!scene) return nil;

    if (gWindow && gWindow.windowScene == scene) return gWindow;

    gWindow.hidden = YES;
    gWindow = [[LSTWindow alloc] initWithWindowScene:scene];
    gWindow.frame = scene.coordinateSpace.bounds;
    gWindow.windowLevel = UIWindowLevelAlert - 1.0;
    gWindow.backgroundColor = [UIColor clearColor];
    gWindow.userInteractionEnabled = YES;
    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = [UIColor clearColor];
    vc.view.userInteractionEnabled = NO;
    gWindow.rootViewController = vc;
    return gWindow;
}

static NSInteger LSTTakeLane(void) {
    if (!gLanes) gLanes = [NSMutableIndexSet indexSet];
    for (NSInteger i = 0; i < gCfg.maxCount; i++) {
        if (![gLanes containsIndex:(NSUInteger)i]) {
            [gLanes addIndex:(NSUInteger)i];
            return i;
        }
    }
    return -1; // 已满
}

static void LSTReleaseLane(NSInteger lane) {
    if (lane >= 0) [gLanes removeIndex:(NSUInteger)lane];
}

static void LSTForgetKey(NSString *key) {
    if (key) [gSeen removeObjectForKey:key];
}

static BOOL LSTIsDuplicate(NSString *key) {
    if (!key) return NO;
    if (!gSeen) gSeen = [NSMutableDictionary dictionary];
    NSNumber *ts = gSeen[key];
    if (ts && (CFAbsoluteTimeGetCurrent() - ts.doubleValue) < 2.0) return YES;
    gSeen[key] = @(CFAbsoluteTimeGetCurrent());
    // 顺手清理过期记录，避免字典无限增长
    if (gSeen.count > 64) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        NSMutableArray *stale = [NSMutableArray array];
        [gSeen enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSNumber *v, BOOL *stop) {
            if (now - v.doubleValue > 30.0) [stale addObject:k];
        }];
        [gSeen removeObjectsForKeys:stale];
    }
    return NO;
}

static UIImage *LSTIconForBundle(NSString *bundleID) {
    if (!gCfg.showIcon || bundleID.length == 0) return nil;
    Class UIImageClass = [UIImage class];
    SEL sel = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if ([UIImageClass respondsToSelector:sel]) {
        @try {
            id (*fn)(id, SEL, NSString *, NSString *, CGFloat) = (id (*)(id, SEL, NSString *, NSString *, CGFloat))(void *)objc_msgSend;
            return fn(UIImageClass, sel, bundleID, @"@2x", 2.0);
        } @catch (__unused NSException *e) {}
    }
    return nil;
}

#pragma mark - 横幅接管

static UIView *LSTFindBanner(UIView *root) {
    UIView *last = nil;
    for (UIView *sub in root.subviews) {
        NSString *cls = NSStringFromClass([sub class]);
        if ([cls containsString:@"BNBannerClientContainerView"] ||
            [cls containsString:@"BannerSourceListenerPresentableView"] ||
            [cls containsString:@"NCNotificationBannerView"] ||
            [cls containsString:@"NotificationBannerView"]) {
            last = sub;
        }
        UIView *deep = LSTFindBanner(sub);
        if (deep) last = deep;
    }
    return last;
}

// 只在横屏接管时清掉最顶层那一个横幅，避免误删别的通知
static void LSTRemoveBannerNow(void) {
    UIView *found = nil;
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        UIView *v = LSTFindBanner(w);
        if (v) found = v;
    }
    if (!found) return;
    found.alpha = 0;
    found.hidden = YES;
    [found removeFromSuperview];
}

#pragma mark - 分屏联动（TrollOpen 越狱版）

// 逆向结论：TrollOpenJB.dylib 直接注入 com.apple.springboard，
// TrollStore 独立版那套 TrollOpenRequestSplitLayout + plist 的 IPC 在越狱版里不存在。
// 越狱版内部用 SpringBoard 进程内 NSNotification "TOJBOpenInSplit" 传递分屏意图。
// 这里在 SpringBoard 内直接往同一条通知上投递。

static NSString *LSTFrontmostBundleID(void) {
    @try {
        Class ctrlClass = objc_getClass("SBApplicationController");
        if (!ctrlClass) return nil;
        id ctrl = LSTMsg((id)ctrlClass, @"sharedInstance");
        if (!ctrl) return nil;
        id raw = LSTMsg(ctrl, @"runningApplications");
        NSArray *list = nil;
        if ([raw isKindOfClass:[NSArray class]]) list = raw;
        else if ([raw isKindOfClass:[NSSet class]]) list = [raw allObjects];
        for (id app in list) {
            if (!LSTBoolSel(app, @"isFrontmost", NO)) continue;
            NSString *bid = LSTStr(app, @"bundleIdentifier");
            if (bid.length) return bid;
        }
    } @catch (__unused NSException *e) {}
    return nil;
}

static BOOL LSTTrollOpenLoaded(void) {
    // TrollOpenJB 里少数没被混淆的类名，只要有一个在就能确认它已注入
    return NSClassFromString(@"TOJBBarGestureBridge")      != nil ||
           NSClassFromString(@"TOJBMultiScreenMenuPanel")  != nil ||
           NSClassFromString(@"TOJBFloatingRouting")       != nil ||
           NSClassFromString(@"TOJBMultiScreenGridOverlayView") != nil;
}

static BOOL LSTPostTrollOpenSplit(NSString *target, NSString *front) {
    if (target.length == 0) return NO;
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    // 键名未从混淆二进制中完全确认，多塞几个候选，多余的会被忽略
    info[@"bundleID"]                     = target;
    info[@"bundleIdentifier"]             = target;
    info[@"targetBundleID"]               = target;
    info[@"targetBundleIdentifier"]       = target;
    info[@"applicationBundleIdentifier"]  = target;
    info[@"appBundleIdentifier"]          = target;
    if (front.length) {
        info[@"sourceBundleID"]           = front;
        info[@"sourceBundleIdentifier"]   = front;
        info[@"frontBundleID"]            = front;
        info[@"splitId"]                  = [NSString stringWithFormat:@"%@|%@", front, target];
    } else {
        info[@"splitId"]                  = target;
    }
    @try {
        [[NSNotificationCenter defaultCenter] postNotificationName:@"TOJBOpenInSplit"
                                                            object:nil
                                                          userInfo:info];
        return YES;
    } @catch (__unused NSException *e) {
        return NO;
    }
}

static void LSTOpenAppFallback(NSString *bid) {
    if (bid.length == 0) return;
    @try {
        Class lsClass = objc_getClass("LSApplicationWorkspace");
        id ws = LSTMsg((id)lsClass, @"defaultWorkspace");
        SEL sel = NSSelectorFromString(@"openApplicationWithBundleID:");
        if ([ws respondsToSelector:sel]) {
            ((BOOL (*)(id, SEL, NSString *))(void *)objc_msgSend)(ws, sel, bid);
        }
    } @catch (__unused NSException *e) {}
}

static void LSTHandleTap(LSTCard *card) {
    if (!card) return;
    NSString *target = card.bundleID;

    [card.layer removeAllAnimations];
    [card removeFromSuperview];
    LSTReleaseLane(card.lane);
    [gCards removeObject:card];
    if (gCards.count == 0 && gWindow) gWindow.hidden = YES;

    if (target.length == 0) return;

    // 左：当前前台（游戏）  右：通知来源（消息 app）
    NSString *front = LSTFrontmostBundleID();
    if ([front isEqualToString:target]) front = nil;

    switch ((int)gCfg.splitBackend) {
        case 2:   // 强制直接打开
            LSTOpenAppFallback(target);
            return;
        case 1:   // 只走 TrollOpen
            LSTPostTrollOpenSplit(target, front);
            return;
        default:  // auto
            break;
    }

    if (LSTTrollOpenLoaded()) {
        if (LSTPostTrollOpenSplit(target, front)) return;
    }
    LSTOpenAppFallback(target);
}

static BOOL LSTEligible(id destination, id request) {
    if (!gCfg.enabled) { LSTLog(@"eligible: disabled by switch"); return NO; }
    if (!request) { LSTLog(@"eligible: no request"); return NO; }
    if (LSTIsLocked()) { LSTLog(@"eligible: locked"); return NO; }
    if (gCfg.onlyLandscape && !LSTIsLandscape()) {
        LSTLog(@"eligible: orientation=%ld -> portrait, skip",
               (long)LSTOrientation());
        return NO;
    }
    if (gCfg.destFilter && destination) {
        NSString *name = NSStringFromClass([destination class]);
        if (name.length &&
            ![name containsString:@"Banner"] && ![name containsString:@"banner"]) {
            LSTLog(@"eligible: destination %@ not banner, skip", name);
            return NO;
        }
    }
    LSTLog(@"eligible: YES dest=%@ ctx=%@",
           NSStringFromClass([destination class]),
           NSStringFromClass([request class]));
    return YES;
}

static void LSTShowTicker(id request) {
    NSString *key = LSTKeyForRequest(request);
    if (LSTIsDuplicate(key)) { LSTLog(@"showTicker: dup %@", key); return; }

    NSInteger lane = LSTTakeLane();
    if (lane < 0) { LSTLog(@"showTicker: lanes full"); return; }

    id content = LSTMsg(request, @"content");
    NSString *title = LSTStr(content, @"title");
    if (!title.length) title = LSTStr(request, @"title");
    NSString *body = LSTStr(content, @"message");
    if (!body.length) body = LSTStr(content, @"subtitle");

    NSString *text;
    if (title.length && body.length)      text = [NSString stringWithFormat:@"%@ · %@", title, body];
    else if (title.length)                text = title;
    else if (body.length)                 text = body;
    else                                  text = @"通知";

    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    text = [text stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    if (text.length > 120) text = [[text substringToIndex:120] stringByAppendingString:@"…"];

    NSString *bid = LSTStr(request, @"sectionIdentifier");
    if (!bid.length) bid = LSTStr(content, @"bundleIdentifier");
    UIImage *icon = LSTIconForBundle(bid);

    UIWindow *win = LSTEnsureWindow();
    if (!win) { LSTLog(@"showTicker: no window/scene"); LSTReleaseLane(lane); return; }

    LSTCard *card = [[LSTCard alloc] initWithText:text icon:icon bundleID:bid];
    card.key  = key;
    card.lane = lane;

    CGRect bounds = win.bounds;
    CGFloat h = CGRectGetHeight(card.bounds);
    CGFloat w = CGRectGetWidth(card.bounds);
    CGFloat y = gCfg.yOffset + lane * (h + 8.0) + h / 2.0;
    CGFloat maxY = CGRectGetHeight(bounds) - h / 2.0 - 4.0;
    if (y > maxY) y = maxY;

    CGFloat startX = CGRectGetWidth(bounds) + w / 2.0;
    CGFloat endX   = -w / 2.0;

    card.center = CGPointMake(startX, y);
    [win addSubview:card];
    win.hidden = NO;

    double dur = LSTClamp((CGRectGetWidth(bounds) + w) / gCfg.speed,
                          gCfg.minDuration, gCfg.maxDuration);

    CABasicAnimation *anim = [CABasicAnimation animationWithKeyPath:@"position.x"];
    anim.fromValue = @(startX);
    anim.toValue   = @(endX);
    anim.duration  = dur;
    anim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    anim.removedOnCompletion = NO;
    anim.fillMode = kCAFillModeForwards;
    [card.layer addAnimation:anim forKey:@"minis.game.move"];
    card.layer.position = CGPointMake(endX, y);

    [gCards addObject:card];
    LSTLog(@"showTicker: lane=%ld w=%.0f h=%.0f dur=%.2f text=%@",
           (long)lane, w, h, dur, text);

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((dur + 0.30) * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (![gCards containsObject:card]) return;   // 已被点击移除
        [card.layer removeAllAnimations];
        [card removeFromSuperview];
        LSTReleaseLane(card.lane);
        [gCards removeObject:card];
        if (gCards.count == 0 && gWindow) gWindow.hidden = YES;
    });
}

// 加载自检：dylib 一旦被 dyld 成功加载并执行到 %ctor，就在屏幕中间弹一条，
// 用来区分「架构不对没加载」和「加载了但逻辑没跑通」。
static void LSTSelfTest(void) {
    UIWindow *win = LSTEnsureWindow();
    if (!win) { LSTLog(@"selftest: no window/scene"); return; }

    LSTCard *card = [[LSTCard alloc] initWithText:@"LSTicker 已加载" icon:nil bundleID:nil];
    CGRect b = win.bounds;
    CGFloat y = CGRectGetHeight(b) * 0.30;

    card.center = CGPointMake(CGRectGetWidth(b) / 2.0, y);
    card.alpha = 0;
    [win addSubview:card];
    win.hidden = NO;

    [UIView animateWithDuration:0.25 animations:^{ card.alpha = 1; } completion:^(BOOL f) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [UIView animateWithDuration:0.3 animations:^{ card.alpha = 0; }
                             completion:^(BOOL fin) { [card removeFromSuperview]; }];
        });
    }];
    LSTLog(@"selftest: banner shown");
}

static void LSTClearAll(void) {
    for (LSTCard *c in [gCards copy]) {
        [c.layer removeAllAnimations];
        [c removeFromSuperview];
        LSTReleaseLane(c.lane);
    }
    [gCards removeAllObjects];
    if (gWindow) gWindow.hidden = YES;
}

#pragma mark - Hook

%hook NCNotificationAlertQueue

- (void)destination:(id)destination willPresentNotificationRequest:(id)request {
    LSTLog(@"hook willPresent dest=%@ req=%@",
           NSStringFromClass([destination class]), NSStringFromClass([request class]));
    %orig;
}

- (void)destination:(id)destination willPresentNotificationRequest:(id)request suppressAlerts:(BOOL)suppress {
    LSTLog(@"hook willPresent+flag suppress=%d", (int)suppress);
    if (!suppress && gCfg.suppressBanner && LSTEligible(destination, request)) {
        // 直接把横幅吃掉，弹幕代替它，零闪烁
        %orig(destination, request, YES);
        LSTOnMain(^{ LSTShowTicker(request); });
        return;
    }
    %orig;
}

- (void)destination:(id)destination didPresentNotificationRequest:(id)request {
    LSTLog(@"hook didPresent dest=%@ req=%@",
           NSStringFromClass([destination class]), NSStringFromClass([request class]));
    %orig;
    if (gCfg.suppressBanner) { LSTLog(@"didPresent: suppressBanner on, skip"); return; }
    if (!LSTEligible(destination, request)) return;
    LSTOnMain(^{
        LSTRemoveBannerNow();
        LSTShowTicker(request);
    });
}

- (void)destination:(id)destination didDismissNotificationRequest:(id)request {
    LSTLog(@"hook didDismiss");
    %orig;
    LSTForgetKey(LSTKeyForRequest(request));
}

%end

#pragma mark - 入口

static BOOL gHooked = NO;
static int  gTries  = 0;

static void LSTTryAttach(void);

static void LSTSetup(void) {
    gCards = [NSMutableArray array];
    gSeen  = [NSMutableDictionary dictionary];
    gLanes = [NSMutableIndexSet indexSet];

    LSTLoadConfig();

    int prefToken = 0;
    notify_register_dispatch(LST_PREF_CHANGED, &prefToken,
                             dispatch_get_main_queue(), ^(int t) {
        LSTLoadConfig();
    });

    int lockToken = 0;
    notify_register_dispatch("com.apple.springboard.lockcomplete", &lockToken,
                             dispatch_get_main_queue(), ^(int t) {
        LSTClearAll();
    });

    [[NSNotificationCenter defaultCenter]
        addObserverForName:UIApplicationWillChangeStatusBarOrientationNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *n) { LSTClearAll(); }];

    [[NSNotificationCenter defaultCenter]
        addObserverForName:UISceneDidEnterBackgroundNotification
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *n) { LSTClearAll(); }];
}

static void LSTTryAttach(void) {
    if (gHooked) return;
    if (objc_getClass("NCNotificationAlertQueue")) {
        gHooked = YES;
        %init(_ungrouped);
        LSTLog(@"attached to NCNotificationAlertQueue after %d retries", gTries);
        return;
    }
    if (gTries == 0 || gTries % 20 == 0) {
        LSTLog(@"waiting for NCNotificationAlertQueue (try %d)", gTries);
    }
    // 原版是死等 8 秒；这里改成每 250ms 重试，最多 30 秒，类一出现立刻挂
    if (++gTries > 120) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ LSTTryAttach(); });
}

%ctor {
    LSTLog(@"=== LSTicker 0.5.0 loaded in pid %d ===",
           (int)[[NSProcessInfo processInfo] processIdentifier]);
    LSTSetup();
    LSTLog(@"cfg: enabled=%d speed=%.0f lane=%d onlyLandscape=%d destFilter=%d tap=%d backend=%d",
           gCfg.enabled, gCfg.speed, gCfg.maxCount, gCfg.onlyLandscape,
           gCfg.destFilter, gCfg.tapToSplit, gCfg.splitBackend);
    LSTTryAttach();

    if (LSTFlag(CFSTR("SelfTest"), YES)) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ LSTSelfTest(); });
    }
}
