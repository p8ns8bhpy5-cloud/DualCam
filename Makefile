DEBUG = 0
FINALPACKAGE = 1

ARCHS = arm64 arm64e

# 与 PreferenceBundle 共享 SDK / 部署目标
include AxsDualCamBuild.mk
include $(THEOS)/makefiles/common.mk

TWEAK_NAME = AxsDualCam
AxsDualCam_FILES = $(wildcard Hooks/*.xm Sources/*.m)
AxsDualCam_CFLAGS = -fobjc-arc -I./Headers -I./Sources -Wno-unused-variable -Wno-unused-function -Wno-unused-const-variable -Wno-unused-parameter -Wno-deprecated-declarations
AxsDualCam_FRAMEWORKS = UIKit Foundation CoreFoundation AVFoundation AVFAudio AudioToolbox CoreMedia CoreGraphics QuartzCore Photos CoreImage CoreVideo

# NathanLR + ElleKit 进程内只有 libellekit，没有 CydiaSubstrate.framework。
# 全部使用运行时 method_setImplementation / class_addMethod（不引用 MSHookMessageEx），
# 因此不链接 CydiaSubstrate；-undefined dynamic_lookup 让个别系统私有符号在运行时解析。
AxsDualCam_LDFLAGS = -undefined dynamic_lookup

# 打包路径：不设置 INSTALL_PATH，使用 roothide/theos 在 rootless scheme 下的默认目录
# var/jb/Library/MobileSubstrate/DynamicLibraries/（与 YinCamera 真机验证一致）。
# 同名 filter plist 由 Theos 自动拷到 dylib 同目录。

include $(THEOS_MAKE_PATH)/tweak.mk
