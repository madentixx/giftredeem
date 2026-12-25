TARGET := iphone:clang:latest:15.0
ARCHS = arm64e
THEOS_PACKAGE_SCHEME = rootless
INSTALL_TARGET_PROCESSES = AppStore
include $(THEOS)/makefiles/common.mk
TWEAK_NAME = giftredeem
giftredeem_FILES = Tweak.x
giftredeem_CFLAGS = -fobjc-arc
giftredeem_FRAMEWORKS = UIKit UniformTypeIdentifiers
include $(THEOS_MAKE_PATH)/tweak.mk
SUBPROJECTS += giftredeemprefs
include $(THEOS_MAKE_PATH)/aggregate.mk
