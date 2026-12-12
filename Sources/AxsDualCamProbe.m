#import "AxsDualCamProbe.h"
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>

static NSString *const kAxsProbeLogName = @"DualCamProbe.log";

@interface AxsDualCamProbe ()
@property (nonatomic, strong) NSFileHandle *handle;
@property (nonatomic, strong) NSLock *writeLock;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, copy) NSString *logPath;
@property (nonatomic, assign) BOOL didDumpTree;
@property (nonatomic, assign) BOOL lastDrawerPresent;
@property (nonatomic, assign) NSInteger drawerDumpCount;
@property (nonatomic, assign) NSInteger tick;
@end

@implementation AxsDualCamProbe

+ (void)axs_start {
    static AxsDualCamProbe *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
        [instance axs_openLog];
        [instance axs_dumpEnvironment];
        // 类结构在后台队列 dump（耗时），视图层级回主线程。
        dispatch_async(instance.queue, ^{
            [instance axs_dumpClasses];
        });
        dispatch_async(dispatch_get_main_queue(), ^{
            [instance axs_startTimer];
        });
    });
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.axs.dualcam.probe", DISPATCH_QUEUE_SERIAL);
        _writeLock = [[NSLock alloc] init];
    }
    return self;
}

#pragma mark - 日志

- (void)axs_openLog {
    // 优先 /var/mobile/Library（YinCamera 已验证相机进程可写），失败回退 Media。
    NSArray<NSString *> *candidates = @[
        @"/var/mobile/Library/DualCamProbe.log",
        @"/var/mobile/Media/DualCamProbe.log",
        @"/var/mobile/DualCamProbe.log",
    ];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *path in candidates) {
        @try {
            NSString *dir = [path stringByDeletingLastPathComponent];
            [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
            if ([[NSData data] writeToFile:path atomically:YES]) {
                self.logPath = path;
                self.handle = [NSFileHandle fileHandleForWritingAtPath:path];
                break;
            }
        } @catch (__unused NSException *e) {}
    }
    [self axs_write:@"\n\n================ DualCam Probe 启动 ================\n"];
    [self axs_write:[NSString stringWithFormat:@"日志文件: %@\n", self.logPath ?: @"<无法创建，将仅尝试兜底>"]];
}

- (void)axs_write:(NSString *)text {
    if (!text) return;
    @try {
        NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
        [self.writeLock lock];
        if (self.handle) {
            [self.handle writeData:data];
        } else if (self.logPath) {
            NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:self.logPath];
            [h seekToEndOfFile];
            [h writeData:data];
            [h closeFile];
        }
        [self.writeLock unlock];
    } @catch (__unused NSException *e) {
        @try { [self.writeLock unlock]; } @catch (__unused NSException *e2) {}
    }
}

- (void)axs_section:(NSString *)title {
    [self axs_write:[NSString stringWithFormat:@"\n========== %@ ==========\n", title]];
}

#pragma mark - 环境

- (NSString *)axs_machineName {
    size_t size = 0;
    sysctlbyname("hw.machine", NULL, &size, NULL, 0);
    char *buf = calloc(1, size);
    if (sysctlbyname("hw.machine", buf, &size, NULL, 0) == 0) {
        NSString *m = [NSString stringWithCString:buf encoding:NSUTF8StringEncoding];
        free(buf);
        return m ?: @"?";
    }
    free(buf);
    return @"?";
}

- (void)axs_dumpEnvironment {
    [self axs_section:@"环境"];
    NSString *ios = [UIDevice currentDevice].systemVersion ?: @"?";
    NSString *machine = [self axs_machineName];
    NSDictionary *info = [[NSBundle mainBundle] infoDictionary] ?: @{};
    NSString *appVer = info[@"CFBundleShortVersionString"] ?: @"?";
    NSString *appBuild = info[@"CFBundleVersion"] ?: @"?";
    NSString *proc = [NSProcessInfo processInfo].processName ?: @"?";
    [self axs_write:[NSString stringWithFormat:
                     @"设备=%@  iOS=%@  相机版本=%@(%@)  进程=%@\n",
                     machine, ios, appVer, appBuild, proc]];

    // CameraUI 实际镜像路径（iOS17 在 dyld_shared_cache 内）
    NSMutableArray *images = [NSMutableArray array];
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (name) {
            NSString *n = [NSString stringWithCString:name encoding:NSUTF8StringEncoding];
            if ([n.lowercaseString containsString:@"cameraui"]) {
                [images addObject:n];
            }
        }
    }
    [self axs_write:[NSString stringWithFormat:@"CameraUI 镜像: %@\n",
                     images.count ? images : @"（未在已加载镜像中找到）"]];

    Class multi = NSClassFromString(@"AVCaptureMultiCamSession");
    Class session = NSClassFromString(@"AVCaptureSession");
    [self axs_write:[NSString stringWithFormat:
                     @"AVCaptureSession=%@  AVCaptureMultiCamSession=%@\n",
                     session ? NSStringFromClass(session) : @"无",
                     multi ? NSStringFromClass(multi) : @"无"]];
    if (multi && [multi respondsToSelector:@selector(isMultiCamSupported)]) {
        BOOL supported = NO;
        @try { supported = ((BOOL (*)(id, SEL))objc_msgSend)(multi, @selector(isMultiCamSupported)); }
        @catch (__unused NSException *e) {}
        [self axs_write:[NSString stringWithFormat:@"isMultiCamSupported=%d\n", supported]];
    }
}

#pragma mark - 类型编码可读化

- (NSString *)axs_decodeType:(const char *)t {
    if (!t) return @"?";
    NSString *s = [NSString stringWithUTF8String:t];
    static NSDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            @"v": @"void", @"B": @"BOOL", @"c": @"char", @"C": @"unsigned char",
            @"s": @"short", @"S": @"unsigned short", @"i": @"int", @"I": @"unsigned int",
            @"l": @"long", @"L": @"unsigned long", @"q": @"long long", @"Q": @"unsigned long long",
            @"f": @"float", @"d": @"double", @"@": @"id", @"#": @"Class",
            @":": @"SEL", @"*": @"char *",
        };
    });
    if (map[s]) return map[s];
    if ([s hasPrefix:@"@\""] && [s hasSuffix:@"\""]) {
        return [s substringWithRange:NSMakeRange(2, s.length - 3)];
    }
    if ([s hasPrefix:@"{"] || [s hasPrefix:@"("]) {
        NSRange eq = [s rangeOfString:@"="];
        if (eq.location != NSNotFound) {
            return [s substringWithRange:NSMakeRange(1, eq.location - 1)];
        }
        return s;
    }
    if ([s hasPrefix:@"^"]) {
        return [NSString stringWithFormat:@"%@ *", [self axs_decodeType:[[s substringFromIndex:1] UTF8String]]];
    }
    return s;
}

- (NSString *)axs_methodSignature:(Method)m isClass:(BOOL)isClass {
    SEL sel = method_getName(m);
    NSString *selName = NSStringFromSelector(sel);

    char retBuf[256] = {0};
    method_getReturnType(m, retBuf, sizeof(retBuf));
    NSString *ret = [self axs_decodeType:retBuf];

    unsigned int nargs = method_getNumberOfArguments(m);
    NSMutableArray<NSString *> *argTypes = [NSMutableArray array];
    // 0=self, 1=_cmd；显式参数从 2 开始
    for (unsigned int i = 2; i < nargs; i++) {
        char argBuf[256] = {0};
        method_getArgumentType(m, i, argBuf, sizeof(argBuf));
        [argTypes addObject:[self axs_decodeType:argBuf]];
    }

    NSMutableString *sig = [NSMutableString stringWithFormat:@"%@ (%@)", isClass ? @"+" : @"-", ret];
    NSArray<NSString *> *parts = [selName componentsSeparatedByString:@":"];
    NSUInteger argIdx = 0;
    for (NSUInteger i = 0; i < parts.count; i++) {
        if (i == 0) {
            [sig appendString:parts[i]];
        } else {
            [sig appendString:@":"];
            if (argIdx < argTypes.count) {
                [sig appendFormat:@"(%@)", argTypes[argIdx]];
                argIdx++;
            }
        }
        if (i < parts.count - 1) [sig appendString:@" "];
    }
    return sig;
}

#pragma mark - 类结构 dump

- (BOOL)axs_shouldDumpClass:(NSString *)name {
    if (!name.length) return NO;
    if ([name hasPrefix:@"CAM"] || [name hasPrefix:@"CU"]) return YES;
    static NSArray *avWhitelist;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        avWhitelist = @[
            @"AVCaptureSession", @"AVCaptureMultiCamSession", @"AVCaptureDevice",
            @"AVCaptureDeviceInput", @"AVCaptureInput", @"AVCaptureOutput",
            @"AVCaptureVideoDataOutput", @"AVCaptureAudioDataOutput",
            @"AVCaptureMovieFileOutput", @"AVCapturePhotoOutput",
            @"AVCaptureConnection", @"AVCaptureInputPort",
            @"AVCaptureVideoPreviewLayer",
        ];
    });
    if ([avWhitelist containsObject:name]) return YES;
    static NSArray *kw;
    static dispatch_once_t once2;
    dispatch_once(&once2, ^{
        kw = @[@"Drawer", @"Viewfinder", @"CaptureController", @"CaptureEngine",
               @"MultiCam", @"PictureInPicture", @"Pip", @"OverlayView",
               @"PreviewLayer", @"ControlDrawer", @"BottomBar", @"ShutterControl",
               @"ElapsedTime", @"ShutterButton", @"ModeDial", @"CameraController"];
    });
    for (NSString *k in kw) {
        if ([name rangeOfString:k options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    }
    return NO;
}

- (void)axs_dumpClasses {
    [self axs_section:@"类结构（CAM/CU/AVCapture 相关）"];
    unsigned int outCount = 0;
    Class *classes = objc_copyClassList(&outCount);
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (unsigned int i = 0; i < outCount; i++) {
        Class c = classes[i];
        NSString *n = NSStringFromClass(c);
        if ([self axs_shouldDumpClass:n]) [names addObject:n];
    }
    free(classes);
    [names sortUsingSelector:@selector(compare:)];
    [self axs_write:[NSString stringWithFormat:@"命中类 %lu 个\n", (unsigned long)names.count]];

    for (NSString *name in names) {
        @autoreleasepool {
            Class cls = NSClassFromString(name);
            if (!cls) continue;
            @try {
                Class sup = class_getSuperclass(cls);
                NSMutableString *line = [NSMutableString stringWithFormat:@"\n@interface %@", name];
                if (sup) [line appendFormat:@" : %@", NSStringFromClass(sup)];
                [line appendString:@"\n"];

                unsigned int pcount = 0;
                Protocol *__unsafe_unretained *protos = class_copyProtocolList(cls, &pcount);
                if (pcount > 0) {
                    [line appendString:@"// protocols: "];
                    for (unsigned int i = 0; i < pcount; i++) {
                        [line appendFormat:@"%@%@", i ? @", " : @"", NSStringFromProtocol(protos[i])];
                    }
                    [line appendString:@"\n"];
                    free(protos);
                }

                unsigned int icount = 0;
                Ivar *ivars = class_copyIvarList(cls, &icount);
                if (icount > 0) {
                    [line appendString:@"// ivars:\n"];
                    for (unsigned int i = 0; i < icount; i++) {
                        const char *iname = ivar_getName(ivars[i]);
                        const char *itype = ivar_getTypeEncoding(ivars[i]);
                        [line appendFormat:@"//   %@ %s;\n",
                         [self axs_decodeType:itype], iname ? iname : "?"];
                    }
                    free(ivars);
                }

                unsigned int mcount = 0;
                Method *methods = class_copyMethodList(cls, &mcount);
                if (mcount > 0) {
                    [line appendString:@"// instance methods:\n"];
                    for (unsigned int i = 0; i < mcount; i++) {
                        [line appendFormat:@"%@;\n", [self axs_methodSignature:methods[i] isClass:NO]];
                    }
                    free(methods);
                }

                Class meta = object_getClass(cls);
                unsigned int ccount = 0;
                Method *cmethods = class_copyMethodList(meta, &ccount);
                if (ccount > 0) {
                    [line appendString:@"// class methods:\n"];
                    for (unsigned int i = 0; i < ccount; i++) {
                        [line appendFormat:@"%@;\n", [self axs_methodSignature:cmethods[i] isClass:YES]];
                    }
                    free(cmethods);
                }
                [self axs_write:line];
            } @catch (__unused NSException *e) {
                [self axs_write:[NSString stringWithFormat:@"\n// dump %@ 失败: %@\n", name, e]];
            }
        }
    }
    [self axs_write:@"\n[类结构 dump 完成]\n"];
}

#pragma mark - 视图层级

- (void)axs_startTimer {
    if (self.timer) return;
    self.tick = 0;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:1.0
                                                  target:self
                                                selector:@selector(axs_tick)
                                                userInfo:nil
                                                 repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (UIWindow *)axs_keyWindow {
    UIWindow *kw = nil;
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) { kw = w; break; }
            }
            if (kw) break;
        }
    }
    if (!kw) kw = [UIApplication sharedApplication].keyWindow;
    return kw;
}

- (NSArray<UIWindow *> *)axs_allWindows {
    NSMutableArray<UIWindow *> *arr = [NSMutableArray array];
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
            if ([scene isKindOfClass:[UIWindowScene class]]) {
                [arr addObjectsFromArray:((UIWindowScene *)scene).windows];
            }
        }
    }
    if (arr.count == 0) {
        UIWindow *kw = [UIApplication sharedApplication].keyWindow;
        if (kw) [arr addObject:kw];
    }
    return arr;
}

- (void)axs_dumpAllWindowsWithTitle:(NSString *)title maxDepth:(NSInteger)maxDepth {
    NSArray<UIWindow *> *wins = [self axs_allWindows];
    [self axs_section:title];
    [self axs_write:[NSString stringWithFormat:@"窗口数=%lu\n", (unsigned long)wins.count]];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < wins.count; i++) {
        UIWindow *w = wins[i];
        [out appendFormat:@"\n--- Window %lu: %@ frame=(%.0f,%.0f,%.0f,%.0f) hidden=%d key=%d ---\n",
         (unsigned long)i, NSStringFromClass([w class]),
         w.frame.origin.x, w.frame.origin.y, w.frame.size.width, w.frame.size.height,
         w.hidden, w.isKeyWindow];
        [self axs_appendTree:w depth:0 maxDepth:maxDepth out:out];
    }
    [self axs_write:out];
    [self axs_write:[NSString stringWithFormat:@"[%@ 完成]\n", title]];
}

- (void)axs_tick {
    self.tick++;
    UIWindow *win = [self axs_keyWindow];
    if (!win) {
        if (self.tick > 300) [self axs_stopTimer];
        return;
    }

    if (!self.didDumpTree) {
        self.didDumpTree = YES;
        [self axs_dumpAllWindowsWithTitle:@"主视图层级（首次出现，全部窗口）" maxDepth:14];
    }

    UIView *drawer = [self axs_findViewOfClass:@"CAMControlDrawer" inView:win];
    BOOL present = (drawer != nil);
    // 抽屉每次“从无到有”出现（上滑）都 dump 一次，最多 3 次，覆盖展开菜单/切换。
    if (present && !self.lastDrawerPresent && self.drawerDumpCount < 3) {
        self.drawerDumpCount++;
        NSInteger seq = self.drawerDumpCount;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            @try {
                UIWindow *w2 = [self axs_keyWindow];
                if (!w2) return;
                UIView *d2 = [self axs_findViewOfClass:@"CAMControlDrawer" inView:w2];
                if (!d2) return;
                [self axs_dumpAllWindowsWithTitle:
                 [NSString stringWithFormat:@"完整窗口层级（抽屉第 %ld 次出现，已等 1s 布局）", (long)seq]
                                          maxDepth:16];
                [self axs_dumpDrawer:d2];
            } @catch (__unused NSException *e) {}
        });
    }
    self.lastDrawerPresent = present;

    if (self.tick > 300) {
        [self axs_write:@"\n[300 秒轮询结束]\n"];
        [self axs_stopTimer];
    }
}

- (void)axs_stopTimer {
    [self.timer invalidate];
    self.timer = nil;
}

- (UIView *)axs_findViewOfClass:(NSString *)className inView:(UIView *)root {
    Class target = NSClassFromString(className);
    if (!target) return nil;
    if ([root isKindOfClass:target]) return root;
    for (UIView *sub in root.subviews) {
        UIView *found = [self axs_findViewOfClass:className inView:sub];
        if (found) return found;
    }
    return nil;
}

- (NSString *)axs_viewLine:(UIView *)v depth:(NSInteger)depth {
    NSMutableString *pad = [NSMutableString string];
    for (NSInteger i = 0; i < depth; i++) [pad appendString:@"  "];
    NSString *cls = NSStringFromClass([v class]);
    CGRect f = v.frame;
    NSString *mark = @"";
    NSString *low = cls.lowercaseString;
    if ([low containsString:@"drawer"] || [low containsString:@"control"] ||
        [low containsString:@"button"] || [low containsString:@"scroll"] ||
        [low containsString:@"preview"] || [low containsString:@"shutter"] ||
        [low containsString:@"bottombar"] || [low containsString:@"viewfinder"] ||
        [low containsString:@"overlay"] || [low containsString:@"pip"]) {
        mark = @" ★";
    }
    NSString *extra = @"";
    if ([v isKindOfClass:[UIControl class]]) {
        UIControl *c = (UIControl *)v;
        extra = [NSString stringWithFormat:@" enabled=%d selected=%d", c.enabled, c.selected];
    }
    return [NSString stringWithFormat:@"%@%@%@ frame=(%.0f,%.0f,%.0f,%.0f) hidden=%d alpha=%.2f tag=%ld%@\n",
            pad, cls, mark, f.origin.x, f.origin.y, f.size.width, f.size.height,
            v.hidden, v.alpha, (long)v.tag, extra];
}

- (void)axs_dumpViewTree:(UIView *)root depth:(NSInteger)depth maxDepth:(NSInteger)maxDepth title:(NSString *)title {
    if (!root) return;
    [self axs_section:title];
    NSMutableString *out = [NSMutableString string];
    [self axs_appendTree:root depth:depth maxDepth:maxDepth out:out];
    [self axs_write:out];
    [self axs_write:[NSString stringWithFormat:@"[%@ 完成]\n", title]];
}

- (void)axs_appendTree:(UIView *)v depth:(NSInteger)depth maxDepth:(NSInteger)maxDepth out:(NSMutableString *)out {
    if (!v || depth > maxDepth) return;
    @try {
        [out appendString:[self axs_viewLine:v depth:depth]];
        for (UIView *sub in v.subviews) {
            [self axs_appendTree:sub depth:depth + 1 maxDepth:maxDepth out:out];
        }
    } @catch (__unused NSException *e) {}
}

- (Ivar)axs_ivarInHierarchy:(Class)cls name:(NSString *)name {
    Class c = cls;
    while (c) {
        Ivar iv = class_getInstanceVariable(c, name.UTF8String);
        if (iv) return iv;
        c = class_getSuperclass(c);
    }
    return nil;
}

- (void)axs_dumpDrawer:(UIView *)drawer {
    [self axs_section:@"★ CAMControlDrawer 实例完整层级"];
    NSMutableString *out = [NSMutableString string];
    [self axs_appendTree:drawer depth:0 maxDepth:20 out:out];
    [self axs_write:out];

    [self axs_section:@"CAMControlDrawer 关键 ivar"];
    NSArray *keys = @[@"_controlMap", @"__scrollView", @"_visibleControlTypes",
                      @"_expandedControl", @"_delegate", @"_presentationDelegate",
                      @"_layoutStyle", @"_orientation", @"_exposureSlider",
                      @"_filterScrubberView", @"_intensitySlider", @"_lowLightSlider"];
    for (NSString *key in keys) {
        @try {
            Ivar iv = [self axs_ivarInHierarchy:[drawer class] name:key];
            if (!iv) {
                [self axs_write:[NSString stringWithFormat:@"%@ = <无此 ivar>\n", key]];
                continue;
            }
            id val = object_getIvar(drawer, iv);
            NSString *desc = @"(nil)";
            if (val) {
                NSString *cls = NSStringFromClass([val class]);
                if ([val isKindOfClass:[NSDictionary class]] ||
                    [val isKindOfClass:[NSArray class]] ||
                    [val isKindOfClass:[NSSet class]]) {
                    desc = [NSString stringWithFormat:@"%@ count=%lu", cls, (unsigned long)[(id)val count]];
                } else if ([val isKindOfClass:[UIView class]]) {
                    UIView *vv = (UIView *)val;
                    desc = [NSString stringWithFormat:@"%@ frame=(%.0f,%.0f,%.0f,%.0f) subviews=%lu",
                            cls, vv.frame.origin.x, vv.frame.origin.y,
                            vv.frame.size.width, vv.frame.size.height,
                            (unsigned long)vv.subviews.count];
                } else {
                    desc = [NSString stringWithFormat:@"%@: %@", cls, [val description]];
                }
            }
            [self axs_write:[NSString stringWithFormat:@"%@ = %@\n", key, desc]];
        } @catch (NSException *e) {
            [self axs_write:[NSString stringWithFormat:@"%@ 读取失败: %@\n", key, e]];
        }
    }
    [self axs_write:@"[抽屉 dump 完成]\n"];
}

@end
