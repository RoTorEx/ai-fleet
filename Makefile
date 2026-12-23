.PHONY: dist-dir build bundle-app run test check public-audit release release-push release-publish clean stop-app reinstall preview

-include local.mk
CODE_SIGN_IDENTITY ?= -

APP_NAME := AIFleet
APP_BUNDLE_NAME := AI Fleet
APP_BUNDLE_ID := dev.ai-fleet
PROJECT_NAME := $(notdir $(CURDIR))
CONSTRUCTION_SIDE := $(HOME)/construction_side
DIST_DIR ?= $(CONSTRUCTION_SIDE)/$(PROJECT_NAME).noindex/dist
SWIFT_BUILD_PATH ?= $(CONSTRUCTION_SIDE)/$(PROJECT_NAME).noindex/swift-build
APP_BUNDLE := $(DIST_DIR)/$(APP_BUNDLE_NAME).app
APP_CONTENTS := $(APP_BUNDLE)/Contents
APP_MACOS := $(APP_CONTENTS)/MacOS
APP_RESOURCES := $(APP_CONTENTS)/Resources
CARGO_TARGET_DIR ?= $(CONSTRUCTION_SIDE)/$(PROJECT_NAME).noindex/rust-build
export CARGO_TARGET_DIR
VERSION ?= $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' AppBundle/Info.plist)

dist-dir:
	@mkdir -p "$(DIST_DIR)"

build: build-session-engine
	swift build --build-path "$(SWIFT_BUILD_PATH)" -c release

.PHONY: build-session-engine check-session-engine
build-session-engine:
	cargo build --manifest-path SessionEngine/Cargo.toml --release --locked

check-session-engine:
	cargo fmt --manifest-path SessionEngine/Cargo.toml --all -- --check
	cargo clippy --manifest-path SessionEngine/Cargo.toml --locked --all-targets -- -D warnings
	cargo test --manifest-path SessionEngine/Cargo.toml --locked

bundle-app: dist-dir build
	@rm -rf "$(APP_BUNDLE)"
	@mkdir -p "$(APP_MACOS)" "$(APP_RESOURCES)"
	@cp "$(SWIFT_BUILD_PATH)/release/ai-fleet" "$(APP_MACOS)/$(APP_NAME)"
	@cp "$(CARGO_TARGET_DIR)/release/fleet-session-engine" "$(APP_MACOS)/fleet-session-engine"
	@chmod +x "$(APP_MACOS)/$(APP_NAME)"
	@xcrun actool AppBundle/Assets.xcassets --compile "$(APP_RESOURCES)" --platform macosx --minimum-deployment-target 13.0 --app-icon AppIcon --output-partial-info-plist "$(APP_RESOURCES)/partial.plist" >/dev/null 2>&1
	@cp AppBundle/Info.plist "$(APP_CONTENTS)/Info.plist"
	@/usr/libexec/PlistBuddy -c "Merge $(APP_RESOURCES)/partial.plist" "$(APP_CONTENTS)/Info.plist" >/dev/null 2>&1 || true
	@rm -f "$(APP_RESOURCES)/partial.plist"
	@./scripts/sign-bundle.sh "$(APP_BUNDLE)" "$(CODE_SIGN_IDENTITY)"
	@echo "Bundled $(APP_BUNDLE)"

run: bundle-app
	open "$(APP_BUNDLE)"

test:
	@./scripts/test-release.sh
	@./scripts/test-install.sh
	@./scripts/test-stage-five-build.sh
	@set -eu; work="$$(mktemp -d)"; trap 'rm -rf "$$work"' EXIT; \
		xcrun --sdk macosx clang -fobjc-arc -framework Foundation -framework AppKit \
		-framework ScriptingBridge SessionEngine/tests/iterm_bridge_test.m -o "$$work/test"; \
		"$$work/test"
	swift test --build-path "$(SWIFT_BUILD_PATH)"

# The Providers tab with invented accounts, as a separate app that never touches the installed one.
preview:
	@./scripts/preview.sh

check: public-audit check-session-engine test
	swift build --build-path "$(SWIFT_BUILD_PATH)" --target AIFleet

public-audit:
	@./scripts/public-audit.sh

release:
	@./scripts/release.sh

release-push:
	@set -eu; \
	test "$$(git branch --show-current)" = main || { echo "Release push requires main" >&2; exit 1; }; \
	test -z "$$(git status --porcelain)" || { echo "Release push requires a clean checkout" >&2; exit 1; }; \
	version="$$($(MAKE) --no-print-directory -s version-value)"; \
	tag="refs/tags/v$$version"; \
	test "$$(git cat-file -t "$$tag")" = tag || { echo "Expected annotated $$tag" >&2; exit 1; }; \
	test "$$(git rev-parse "$$tag^{commit}")" = "$$(git rev-parse HEAD)" || { echo "$$tag must identify HEAD" >&2; exit 1; }; \
	git push --no-follow-tags origin refs/heads/main:refs/heads/main; \
	git push --no-follow-tags origin "$$tag:$$tag"

release-publish: check-release-architecture
	@$(MAKE) bundle-app
	@set -eu; \
	printf '%s\n' "$(VERSION)" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$$' || { echo "ERROR: invalid VERSION=$(VERSION)" >&2; exit 1; }; \
	plist_version="$$($(MAKE) --no-print-directory -s version-value)"; \
	test "$(VERSION)" = "$$plist_version" || { echo "ERROR: VERSION=$(VERSION) does not match Info.plist $$plist_version" >&2; exit 1; }; \
	case "$$(uname -m)" in arm64) arch=aarch64 ;; *) echo "ERROR: unsupported architecture $$(uname -m)" >&2; exit 1 ;; esac; \
	release_dir="$(DIST_DIR)/release"; \
	archive="$(APP_NAME)-v$(VERSION)-macos-$$arch.zip"; \
	mkdir -p "$$release_dir"; \
	rm -f "$$release_dir/$$archive" "$$release_dir/$$archive.sha256"; \
	plutil -lint "$(APP_CONTENTS)/Info.plist" >/dev/null; \
	codesign --verify --deep --strict "$(APP_BUNDLE)"; \
	test "$$(lipo -archs "$(APP_MACOS)/$(APP_NAME)")" = arm64; \
	test "$$(lipo -archs "$(APP_MACOS)/fleet-session-engine")" = arm64; \
	ditto -c -k --sequesterRsrc --keepParent "$(APP_BUNDLE)" "$$release_dir/$$archive"; \
	cd "$$release_dir"; \
	shasum -a 256 "$$archive" > "$$archive.sha256"; \
	echo "Created $$release_dir/$$archive"

.PHONY: version-value
version-value:
	@/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' AppBundle/Info.plist

clean:
	rm -rf .build "$(SWIFT_BUILD_PATH)" "$(DIST_DIR)"

stop-app:
	@if pgrep -x "$(APP_NAME)" >/dev/null 2>&1; then \
		echo "Stopping running $(APP_NAME)"; \
		osascript -e 'tell application id "$(APP_BUNDLE_ID)" to quit' >/dev/null 2>&1 || true; \
		for attempt in 1 2 3 4 5 6 7 8 9 10; do \
			pgrep -x "$(APP_NAME)" >/dev/null 2>&1 || break; \
			sleep 0.2; \
		done; \
		if pgrep -x "$(APP_NAME)" >/dev/null 2>&1; then \
			pkill -x "$(APP_NAME)" >/dev/null 2>&1 || true; \
		fi; \
		for attempt in 1 2 3 4 5 6 7 8 9 10; do \
			pgrep -x "$(APP_NAME)" >/dev/null 2>&1 || break; \
			sleep 0.2; \
		done; \
	fi

reinstall: bundle-app
	@./scripts/install.sh --system --from-bundle "$(APP_BUNDLE)"

.PHONY: check-release-architecture signing-info
check-release-architecture:
	@test "$$(uname -m)" = arm64 || { echo 'ERROR: future releases require native Apple Silicon.' >&2; exit 1; }

signing-info:
	@./scripts/signing-info.sh "$(APP_BUNDLE)"
