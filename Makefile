ROOT_DIR := $(CURDIR)
MACOS_DIR := $(ROOT_DIR)/apps/macos
MACOS_BUILD := $(MACOS_DIR)/.build
MODULE_CACHE := $(MACOS_BUILD)/module-cache
SPM_CACHE := $(MACOS_BUILD)/spm

SWIFT_ENV := CLANG_MODULE_CACHE_PATH="$(MODULE_CACHE)" SWIFTPM_MODULECACHE_OVERRIDE="$(MODULE_CACHE)"
SWIFT_FLAGS := --disable-sandbox --package-path "$(MACOS_DIR)" \
	--cache-path "$(SPM_CACHE)/cache" \
	--config-path "$(SPM_CACHE)/config" \
	--security-path "$(SPM_CACHE)/security" \
	-Xswiftc -module-cache-path -Xswiftc "$(MODULE_CACHE)"

.PHONY: macos-build macos-test macos-run mobile-test mobile-ios clean

macos-build:
	@mkdir -p "$(MODULE_CACHE)" "$(SPM_CACHE)"
	$(SWIFT_ENV) swift build $(SWIFT_FLAGS)

macos-test:
	@mkdir -p "$(MODULE_CACHE)" "$(SPM_CACHE)"
	$(SWIFT_ENV) swift test $(SWIFT_FLAGS)

macos-run:
	@mkdir -p "$(MODULE_CACHE)" "$(SPM_CACHE)"
	$(SWIFT_ENV) swift run $(SWIFT_FLAGS) MacroDeckApp

mobile-test:
	cd apps/mobile && flutter analyze && flutter test

mobile-ios:
	cd apps/mobile && flutter build ios --simulator --no-codesign

clean:
	rm -rf "$(MACOS_BUILD)" apps/mobile/build
