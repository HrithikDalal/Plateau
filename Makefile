# Plateau — builds with plain swiftc (no Xcode, no SwiftPM needed).
#
#   make test      run unit + simulated-scenario tests (no hardware access)
#   make app       build build/Plateau.app (ad-hoc signed)
#   make helper    build build/com.plateau.helper (NOT installed)
#   make probe     read-only SMC key probe of this Mac (no root, no writes)
#   make run       build and open the app
#   make clean

CLT        ?= $(shell xcode-select -p)
TESTING_FW := $(CLT)/Library/Developer/Frameworks
TESTING_LIB:= $(CLT)/Library/Developer/usr/lib
TESTING_PLUGINS := $(CLT)/usr/lib/swift/host/plugins/testing
TARGET     := arm64-apple-macos14
SWIFTFLAGS := -target $(TARGET) -swift-version 5 -O -parse-as-library
BUILD      := build

CORE     := $(wildcard Sources/Core/*.swift)
HARDWARE := $(wildcard Sources/Hardware/*.swift)
APP      := $(wildcard Sources/App/*.swift)
HELPER   := $(wildcard Sources/Helper/*.swift)
TESTS    := $(wildcard Sources/Tests/*.swift)
BRIDGE   := Sources/Hardware/SMCBridge.h

APP_BUNDLE := $(BUILD)/Plateau.app

.PHONY: all test app helper probe run clean FORCE

# GNU Make 3.81 (the macOS one) compares file times to the whole second, so an edit made in the same
# second as the last build is missed and stale binaries run. Every binary therefore rebuilds on each make.
FORCE:

all: test app helper

$(BUILD):
	mkdir -p $(BUILD)

# Tests compile the helper's controller too (against a fake SMC); never the daemon or @main.
HELPER_TESTABLE := Sources/Helper/SMCController.swift Sources/Helper/AdapterVerification.swift \
                   Sources/Helper/HelperService.swift Sources/Helper/HelperSocketServer.swift \
                   Sources/Helper/MacOSLimitControl.swift Sources/Helper/MacOSLimitVerification.swift

# The app's model (no SwiftUI views): its helper wiring runs in the tests through AppHooks.
APP_TESTABLE := Sources/App/AppModel.swift

$(BUILD)/PlateauTests: FORCE $(CORE) $(HARDWARE) $(HELPER_TESTABLE) $(APP_TESTABLE) $(TESTS) $(BRIDGE) | $(BUILD)
	swiftc -target $(TARGET) -swift-version 5 -parse-as-library -module-name PlateauTests \
	  -import-objc-header $(BRIDGE) \
	  -F $(TESTING_FW) -plugin-path $(TESTING_PLUGINS) \
	  -Xlinker -rpath -Xlinker $(TESTING_FW) -Xlinker -rpath -Xlinker $(TESTING_LIB) \
	  $(CORE) $(HARDWARE) $(HELPER_TESTABLE) $(APP_TESTABLE) $(TESTS) -o $@

test: $(BUILD)/PlateauTests
	$(BUILD)/PlateauTests

$(BUILD)/Plateau: FORCE $(CORE) $(HARDWARE) $(APP) $(BRIDGE) | $(BUILD)
	swiftc $(SWIFTFLAGS) -module-name Plateau -import-objc-header $(BRIDGE) \
	  $(CORE) $(HARDWARE) $(APP) -o $@

$(BUILD)/com.plateau.helper: FORCE $(CORE) $(HARDWARE) $(HELPER) $(BRIDGE) | $(BUILD)
	swiftc $(SWIFTFLAGS) -module-name PlateauHelper -import-objc-header $(BRIDGE) \
	  $(CORE) $(HARDWARE) $(HELPER) -o $@
	codesign --force --sign - --identifier com.plateau.helper $@

helper: $(BUILD)/com.plateau.helper

app: $(BUILD)/Plateau Resources/Info.plist
	rm -rf $(APP_BUNDLE)
	mkdir -p $(APP_BUNDLE)/Contents/MacOS $(APP_BUNDLE)/Contents/Resources
	cp $(BUILD)/Plateau $(APP_BUNDLE)/Contents/MacOS/Plateau
	cp Resources/Info.plist $(APP_BUNDLE)/Contents/Info.plist
	codesign --force --sign - $(APP_BUNDLE)
	@echo "Built $(APP_BUNDLE)"

probe: helper
	$(BUILD)/com.plateau.helper --probe

run: app
	open $(APP_BUNDLE)

clean:
	rm -rf $(BUILD)
