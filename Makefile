# IPSweep build helpers. Two build paths share the same sources:
#   - IPSweep.xcodeproj (generated from project.yml by XcodeGen) for working in Xcode
#   - SwiftPM (Package.swift) for `make app`, `make test` and the CLI
# SwiftUI's macros need a full Xcode toolchain, not just the Command Line Tools, so
# DEVELOPER_DIR points at Xcode unless you override it.

APP_NAME    := IPSweep
# Version, build number and deployment target live in project.yml so Xcode and the
# Makefile stamp identical bundles.
VERSION     := $(shell awk -F'"' '/MARKETING_VERSION:/ {print $$2; exit}' project.yml)
BUILD       := $(shell awk -F'"' '/CURRENT_PROJECT_VERSION:/ {print $$2; exit}' project.yml)
# Stamped into Info.plist for the About panel and status bar; "-dirty" marks uncommitted changes.
COMMIT      := $(shell git rev-parse --short HEAD 2>/dev/null)$(shell git diff --quiet HEAD 2>/dev/null || echo -dirty)
BUILD_DATE  := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)
MIN_MACOS   := $(shell awk -F'"' '/MACOSX_DEPLOYMENT_TARGET:/ {print $$2; exit}' project.yml)
XCODE       ?= $(firstword $(wildcard /Applications/Xcode.app /Applications/Xcode-beta.app))
export DEVELOPER_DIR ?= $(XCODE)/Contents/Developer

BUILD_DIR   := build
APP         := $(BUILD_DIR)/$(APP_NAME).app
APPICONSET  := Sources/IPSweep/Assets.xcassets/AppIcon.appiconset
CONFIG      ?= release
BIN_DIR      = $(shell swift build -c $(CONFIG) --show-bin-path)

.PHONY: all app run cli test xcode xcode-build xcode-test icon install clean

all: app

# --- Xcode --------------------------------------------------------------------

xcode:
	xcodegen generate
	@echo "Open IPSweep.xcodeproj"

xcode-build:
	xcodebuild -project IPSweep.xcodeproj -scheme IPSweep -configuration Debug \
		-derivedDataPath $(BUILD_DIR)/DerivedData build

xcode-test:
	xcodebuild -project IPSweep.xcodeproj -scheme IPSweep -configuration Debug \
		-derivedDataPath $(BUILD_DIR)/DerivedData test

# --- SwiftPM ------------------------------------------------------------------

app: $(BUILD_DIR)/AppIcon.icns
	swift build -c $(CONFIG) --product $(APP_NAME)
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp "$(BIN_DIR)/$(APP_NAME)" "$(APP)/Contents/MacOS/$(APP_NAME)"
	sed -e 's/$$(MARKETING_VERSION)/$(VERSION)/' -e 's/$$(CURRENT_PROJECT_VERSION)/$(BUILD)/' \
		-e 's/$$(MACOSX_DEPLOYMENT_TARGET)/$(MIN_MACOS)/' -e 's/$$(EXECUTABLE_NAME)/$(APP_NAME)/' -e 's/$$(PRODUCT_BUNDLE_IDENTIFIER)/com.todddube.$(APP_NAME)/' \
		-e 's/$$(IPSWEEP_BUILD_COMMIT)/$(COMMIT)/' -e 's/$$(IPSWEEP_BUILD_DATE)/$(BUILD_DATE)/' \
		Packaging/Info.plist > "$(APP)/Contents/Info.plist"
	cp $(BUILD_DIR)/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	codesign --force --sign - --timestamp=none "$(APP)"
	@echo "Built $(APP)"

# Regenerates the icon PNGs in the asset catalog from the drawing script.
icon:
	swift Scripts/make-icon.swift $(APPICONSET)

$(BUILD_DIR)/AppIcon.icns: $(wildcard $(APPICONSET)/*.png)
	mkdir -p $(BUILD_DIR)
	rm -rf $(BUILD_DIR)/AppIcon.iconset
	mkdir -p $(BUILD_DIR)/AppIcon.iconset
	cp $(APPICONSET)/*.png $(BUILD_DIR)/AppIcon.iconset/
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
