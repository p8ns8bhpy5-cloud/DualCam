#pragma once

#import <Foundation/Foundation.h>

@interface AxsDualCamConfig : NSObject
+ (instancetype)axs_dualcam_shared;
- (BOOL)axs_dualcam_isEnabled;
- (id)axs_dualcam_valueForKey:(NSString *)key defaultValue:(id)defaultValue;
- (void)axs_dualcam_reload;
@end
