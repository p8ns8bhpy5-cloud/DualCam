#import <UIKit/UIKit.h>
#import "AxsDualCamProbe.h"

// 临时探针：相机主控制器首次出现时启动 dump（只读，不改变任何行为）。
// iOS17 上类名若有差异，%hook 不生效也不会崩溃；%ctor 的延迟兜底仍会 dump 类结构。
%hook CAMViewfinderViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    @try {
        [AxsDualCamProbe axs_start];
    } @catch (__unused NSException *e) {}
}

%end

%ctor {
    @autoreleasepool {
        // 兜底：相机启动 8 秒后无论 UI 回调是否命中都启动一次（dispatch_once 幂等）。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            @try {
                [AxsDualCamProbe axs_start];
            } @catch (__unused NSException *e) {}
        });
    }
}
