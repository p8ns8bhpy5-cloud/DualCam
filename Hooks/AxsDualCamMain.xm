// =============================================================================
//  AxsDualCamMain.xm — 双屏拍摄 · 真机探针入口（rootless / NathanLR + ElleKit）
//
//  本文件只使用 Logos 的 %ctor，不使用 %hook：探针通过 objc_copyClassList
//  遍历类结构、通过 keyWindow 轮询视图层级，不需要 method swizzle，因此
//  不引用 MSHookMessageEx、不链接 CydiaSubstrate，可在仅有 libellekit 的
//  相机进程正常注入（与已验收的 YinCamera 同一套链接策略）。
//
//  启动时机：相机 App 进程加载后延迟 6 秒，等 CameraUI 与相机界面就绪，
//  再由 AxsDualCamProbe 做一次性 dump（dispatch_once 幂等，只读不改行为）。
// =============================================================================

#import <UIKit/UIKit.h>
#import "AxsDualCamProbe.h"

%ctor {
    @autoreleasepool {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            @try {
                [AxsDualCamProbe axs_start];
            } @catch (__unused NSException *e) {}
        });
    }
}
