TARGET := iphone:clang:16.5:15.0

# arm64e 设备（A12 及以上）与 roothide 环境必须提供 arm64e 切片。
# macOS 上的 Apple ld64 支持，Linux 上的 lld 不支持，所以分开处理。
ifeq ($(shell uname -s),Darwin)
ARCHS = arm64 arm64e
else
ARCHS = arm64e
endif

ifeq ($(shell uname -s),Linux)
# cctools-port 的 ld64 支持 arm64e 的认证指针重定位，优先用它；
# 没有时退回 lld（只能出 arm64，产物不可用于设备）。
ifneq ($(wildcard /usr/local/bin/ld64),)
LDFLAGS += --ld-path=/usr/local/bin/ld64
else
LDFLAGS += -fuse-ld=lld
endif
endif

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

# ---------------- 插件本体 ----------------
TWEAK_NAME = LSTicker
LSTicker_FILES = Tweak.xm
LSTicker_CFLAGS = -fobjc-arc
LSTicker_FRAMEWORKS = UIKit Foundation QuartzCore CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk

# ---------------- 设置面板 ----------------
# 默认不打进包里：roothide 要求 arm64e，Linux 构建出的 arm64 bundle 会被
# Preferences 的 dlopen_preflight 拒绝。需要时用 make WITH_PREFS=1 打开。
ifeq ($(WITH_PREFS),1)
BUNDLE_NAME = LSTickerPrefs
LSTickerPrefs_INSTALL_PATH = /Library/PreferenceBundles
LSTickerPrefs_FILES = LSTickerRootListController.m LSTLogController.m
LSTickerPrefs_FRAMEWORKS = UIKit Foundation
LSTickerPrefs_PRIVATE_FRAMEWORKS = Preferences
LSTickerPrefs_CFLAGS = -fobjc-arc
LSTickerPrefs_LDFLAGS = -Wl,-undefined,dynamic_lookup

include $(THEOS_MAKE_PATH)/bundle.mk
endif
