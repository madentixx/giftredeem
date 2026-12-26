TARGET := iphone:clang:latest:15.0
ARCHS = arm64e
include $(THEOS)/makefiles/common.mk
BUNDLE_NAME = GiftRedeemPrefs
GiftRedeemPrefs_FILES = Root.m
GiftRedeemPrefs_INSTALL_PATH = /Library/PreferenceBundles
GiftRedeemPrefs_FRAMEWORKS = UIKit UniformTypeIdentifiers
GiftRedeemPrefs_PRIVATE_FRAMEWORKS = Preferences
GiftRedeemPrefs_CFLAGS = -fobjc-arc
include $(THEOS_MAKE_PATH)/bundle.mk
