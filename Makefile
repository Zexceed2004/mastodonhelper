THEOS_PACKAGE_SCHEME = rootless
ARCHS = arm64 arm64e
TARGET := iphone:clang:15.6:15.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = MastodonEnhancer

$(TWEAK_NAME)_FILES = Tweak.x
$(TWEAK_NAME)_CFLAGS = -fobjc-arc
$(TWEAK_NAME)_FRAMEWORKS = UIKit AVFoundation AVKit Photos

include $(THEOS_MAKE_PATH)/tweak.mk
