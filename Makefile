.DEFAULT_GOAL := build
.NOTPARALLEL:
.PHONY: generate build test install clean

BUILD_DIR := .build
PROJECT := $(BUILD_DIR)/Velo.xcodeproj
DERIVED_DATA := $(BUILD_DIR)/DerivedData
APP := $(DERIVED_DATA)/Build/Products/Release/Velo.app
INSTALL_APP := /Applications/Velo.app

CODE_SIGNING_ALLOWED ?= YES
XCODEBUILD := xcodebuild -project "$(PROJECT)" -configuration Release \
	-destination 'platform=macOS,arch=$(shell uname -m)' \
	-derivedDataPath "$(DERIVED_DATA)" CODE_SIGNING_ALLOWED=$(CODE_SIGNING_ALLOWED)

generate:
	mkdir -p "$(BUILD_DIR)"
	VELO_PROJECT_ROOT_SUFFIX=/.. xcodegen generate --project "$(BUILD_DIR)"

build: generate
	$(XCODEBUILD) -scheme Velo build

test: generate
	$(XCODEBUILD) -scheme VeloCoreTests test

install: build
	@set -eu; \
	stage=$$(mktemp -d "$(dir $(INSTALL_APP)).velo-install.XXXXXX"); \
	trap 'if [ ! -e "$(INSTALL_APP)" ] && [ ! -L "$(INSTALL_APP)" ]; then \
		if [ -e "$$stage/previous.app" ] || [ -L "$$stage/previous.app" ]; then \
			mv "$$stage/previous.app" "$(INSTALL_APP)" || exit 1; \
		fi; \
	fi; rm -rf "$$stage"' EXIT; \
	trap 'exit 1' HUP INT TERM; \
	ditto "$(APP)" "$$stage/Velo.app"; \
	pkill -u "$$(id -u)" -x Velo || [ "$$?" -eq 1 ]; \
	attempts=0; \
	while pgrep -u "$$(id -u)" -x Velo >/dev/null; do \
		attempts=$$((attempts + 1)); \
		if [ "$$attempts" -ge 50 ]; then echo "Velo did not exit." >&2; exit 1; fi; \
		sleep 0.2; \
	done; \
	if [ -e "$(INSTALL_APP)" ] || [ -L "$(INSTALL_APP)" ]; then \
		mv "$(INSTALL_APP)" "$$stage/previous.app"; \
	fi; \
	mv "$$stage/Velo.app" "$(INSTALL_APP)"; \
	open -n "$(INSTALL_APP)" || (sleep 0.5 && open "$(INSTALL_APP)")

clean:
	rm -rf "$(BUILD_DIR)"
