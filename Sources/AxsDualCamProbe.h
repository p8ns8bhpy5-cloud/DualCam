#pragma once

#import <Foundation/Foundation.h>

// 临时真机探针：在 com.apple.camera 进程内只读 dump iOS17 CameraUI 的
// 类/方法/ivar 与视图层级，写入 /var/mobile/Library/DualCamProbe.log。
// 不 hook 任何会改变相机行为的方法，仅在 viewDidAppear 后启动一次。
@interface AxsDualCamProbe : NSObject

+ (void)axs_start;

@end
