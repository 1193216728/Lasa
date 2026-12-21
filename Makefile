TARGET := iphone:clang:16.4:15.0
ARCHS = arm64 arm64e

INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LSTicker
LSTicker_FILES = Tweak.xm
LSTicker_CFLAGS = -fobjc-arc
LSTicker_FRAMEWORKS = UIKit Foundation QuartzCore CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk
