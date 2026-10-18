# IPSweep build helpers. SwiftUI's macros need a full Xcode toolchain, not just the
# Command Line Tools, so DEVELOPER_DIR points at Xcode unless you override it.

APP_NAME    := IPSweep
VERSION     := 0.1.0
BUILD       := $(shell git rev-list --count HEAD 2>/dev/null || echo 1)
XCODE       ?= $(firstword $(wildcard /Applications/Xcode.app /Applications/Xcode-beta.app))
export DEVELOPER_DIR ?= $(XCODE)/Contents/Developer

BUILD_DIR   := build
APP         := $(BUILD_DIR)/$(APP_NAME).app
CONFIG      ?= release
BIN_DIR      = $(shell swift build -c $(CONFIG) --show-bin-path)

.PHONY: all app run cli test icon install clean

all: app

app: icon
	swift build -c $(CONFIG) --product $(APP_NAME)
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp "$(BIN_DIR)/$(APP_NAME)" "$(APP)/Contents/MacOS/$(APP_NAME)"
	sed -e 's/__VERSION__/$(VERSION)/' -e 's/__BUILD__/$(BUILD)/' Packaging/Info.plist > "$(APP)/Contents/Info.plist"
	cp $(BUILD_DIR)/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	codesign --force --sign - --timestamp=none "$(APP)"
	@echo "Built $(APP)"

icon: $(BUILD_DIR)/AppIcon.icns

$(BUILD_DIR)/AppIcon.icns: Scripts/make-icon.swift
	mkdir -p $(BUILD_DIR)
	rm -rf $(BUILD_DIR)/AppIcon.iconset
	swift Scripts/make-icon.swift $(BUILD_DIR)/AppIcon.iconset
	iconutil -c icns $(BUILD_DIR)/AppIcon.iconset -o $@

run: app
	open "$(APP)"

cli:
	swift build -c $(CONFIG) --product ipsweep-cli
	@echo "$(BIN_DIR)/ipsweep-cli"

test:
	swift test

install: app
	ditto "$(APP)" "/Applications/$(APP_NAME).app"

clean:
	rm -rf $(BUILD_DIR) .build
