#import "AxsDualCamConfig.h"
#import "AxsDualCamPreferences.h"

@interface AxsDualCamConfig ()
@property (atomic, copy) NSDictionary *snapshot;
@property (nonatomic, strong) dispatch_queue_t reloadQueue;
@end

static void axs_dualcam_preferencesDidChange(CFNotificationCenterRef center, void *observer,
                                          CFStringRef name, const void *object, CFDictionaryRef info) {
    AxsDualCamConfig *config = (__bridge AxsDualCamConfig *)observer;
    dispatch_async(config.reloadQueue, ^{
        [config axs_dualcam_reload];
    });
}

@implementation AxsDualCamConfig

+ (instancetype)axs_dualcam_shared {
    static AxsDualCamConfig *instance;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[self alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _reloadQueue = dispatch_queue_create("com.axs.dualcam.preferences", DISPATCH_QUEUE_SERIAL);
        [self axs_dualcam_reload];
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
            (__bridge const void *)self, axs_dualcam_preferencesDidChange,
            (__bridge CFStringRef)AxsDualCamPreferencesChanged, NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately);
        // Close the window between the first read and observer registration.
        dispatch_async(_reloadQueue, ^{ [self axs_dualcam_reload]; });
    }
    return self;
}

- (void)axs_dualcam_reload {
    self.snapshot = axs_dualcam_readPreferences();
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:AxsDualCamPreferencesChanged object:self];
    });
}

- (id)axs_dualcam_valueForKey:(NSString *)key defaultValue:(id)defaultValue {
    return self.snapshot[key] ?: defaultValue;
}

- (BOOL)axs_dualcam_isEnabled {
    id value = [self axs_dualcam_valueForKey:@"enabled" defaultValue:@(YES)];
    return [value isKindOfClass:[NSNumber class]] ? [value boolValue] : YES;
}

- (void)dealloc {
    CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                            (__bridge const void *)self);
}

@end
