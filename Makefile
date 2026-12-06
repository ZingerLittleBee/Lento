SHELL := /bin/bash

ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
APP := $(ROOT)/dist/Lento.app
PROTOTYPE := $(ROOT)/dist/LentoPrototype.app
RUST_LIB_DIR := $(ROOT)/target/release
METALLIB_DIR := $(ROOT)/target/mlx-metallib
ICONSET := $(ROOT)/target/AppIcon.iconset
ICON := $(ROOT)/target/AppIcon.icns
DEPLOYMENT_TARGET := 14.0
SIGN_IDENTITY ?= $(shell security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ { print $$2; exit }')
CODESIGN_TIMESTAMP ?= --timestamp=none
CODESIGN := codesign --force --options runtime $(CODESIGN_TIMESTAMP) --sign "$(if $(SIGN_IDENTITY),$(SIGN_IDENTITY),-)"
SPARKLE := $(APP)/Contents/Frameworks/Sparkle.framework

.PHONY: app core swift icon run prototype clean publish

app: swift icon
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources" "$(APP)/Contents/Frameworks"
	cp "$(ROOT)/macos/.build/release/Lento" "$(APP)/Contents/MacOS/Lento"
	cp "$(ROOT)/macos/Resources/Info.plist" "$(APP)/Contents/Info.plist"
	cp "$(METALLIB_DIR)/mlx.metallib" "$(APP)/Contents/Resources/mlx.metallib"
	cp "$(ROOT)/macos/Resources/vad_causal_mel_fp16.safetensors" "$(APP)/Contents/Resources/"
	cp "$(ICON)" "$(APP)/Contents/Resources/AppIcon.icns"
	ditto "$(ROOT)/macos/.build/release/Sparkle.framework" "$(SPARKLE)"
	rm -rf "$(SPARKLE)/XPCServices" "$(SPARKLE)/Versions/B/XPCServices"
	$(CODESIGN) "$(SPARKLE)/Versions/B/Autoupdate"
	$(CODESIGN) "$(SPARKLE)/Versions/B/Updater.app"
	$(CODESIGN) "$(SPARKLE)"
	$(CODESIGN) --entitlements "$(ROOT)/macos/Resources/Lento.entitlements" "$(APP)"
	@echo "Built $(APP)"

core:
	cd "$(ROOT)" && MACOSX_DEPLOYMENT_TARGET=$(DEPLOYMENT_TARGET) CMAKE_OSX_DEPLOYMENT_TARGET=$(DEPLOYMENT_TARGET) \
		MLX_RS_METAL_PATH="$(METALLIB_DIR)" cargo build --release -p lento-core

swift: core
	cd "$(ROOT)/macos" && swift build -c release -Xlinker -L"$(RUST_LIB_DIR)" -Xlinker -w \
		-Xlinker -rpath -Xlinker @loader_path/../Frameworks

icon: $(ICON)

$(ICON): $(ROOT)/macos/Scripts/make_icon.swift
	rm -rf "$(ICONSET)"
	swift "$(ROOT)/macos/Scripts/make_icon.swift" "$(ICONSET)"
	iconutil -c icns "$(ICONSET)" -o "$(ICON)"

run: app
	open "$(APP)"

prototype: icon
	cd "$(ROOT)/prototype" && swift build -c release
	rm -rf "$(PROTOTYPE)"
	mkdir -p "$(PROTOTYPE)/Contents/MacOS" "$(PROTOTYPE)/Contents/Resources"
	cp "$(ROOT)/prototype/.build/release/LentoPrototype" "$(PROTOTYPE)/Contents/MacOS/LentoPrototype"
	cp "$(ROOT)/prototype/Info.plist" "$(PROTOTYPE)/Contents/Info.plist"
	cp "$(ICON)" "$(PROTOTYPE)/Contents/Resources/AppIcon.icns"
	codesign --force --sign - "$(PROTOTYPE)"
	open "$(PROTOTYPE)"

publish:
	@VERSION="$(VERSION)" DRY_RUN="$(DRY_RUN)" YES="$(YES)" "$(ROOT)/macos/Scripts/publish.sh"

clean:
	rm -rf "$(ROOT)/dist" "$(ROOT)/macos/.build" "$(ROOT)/prototype/.build"
	cd "$(ROOT)" && cargo clean
