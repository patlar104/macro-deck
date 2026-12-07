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

.PHONY: macos-build macos-test macos-run mobile-test mobile-ios protocol-check secrets-check docker-checks ci ci-docker clean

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

protocol-check:
	PYTHONDONTWRITEBYTECODE=1 python3 .agents/skills/protocol-sync/scripts/test_validate_protocol.py
	python3 .agents/skills/protocol-sync/scripts/validate_protocol.py
	@if command -v check-jsonschema >/dev/null 2>&1; then \
		check-jsonschema --check-metaschema protocol/schema/v1/profile.schema.json protocol/schema/v1/messages.schema.json && \
		check-jsonschema --schemafile protocol/schema/v1/profile.schema.json protocol/fixtures/*.json; \
	else \
		echo "Note: install check-jsonschema (brew install check-jsonschema) for full Draft 2020-12 metaschema checks."; \
	fi

secrets-check:
	@if command -v gitleaks >/dev/null 2>&1; then \
		gitleaks git --config .gitleaks.toml --redact .; \
	else \
		echo "Note: install gitleaks (brew install gitleaks) to enable local secret scanning."; \
	fi

docker-checks:
	@command -v docker >/dev/null 2>&1 || { \
		echo "Docker is not installed or not on PATH. Install Docker Desktop (https://www.docker.com/products/docker-desktop/) or OrbStack, start it, then re-run 'make docker-checks'."; \
		exit 1; \
	}
	docker compose -f docker-compose.ci.yml run --rm --build protocol
	@if [ -f .git ]; then \
		GIT_COMMON_DIR="$$(git rev-parse --path-format=absolute --git-common-dir)" \
		docker compose -f docker-compose.ci.yml -f docker-compose.ci.worktree.yml run --rm secrets; \
	else \
		docker compose -f docker-compose.ci.yml run --rm secrets; \
	fi

ci: protocol-check secrets-check macos-build macos-test mobile-test

ci-docker: docker-checks macos-build macos-test mobile-test

clean:
	rm -rf "$(MACOS_BUILD)" apps/mobile/build
