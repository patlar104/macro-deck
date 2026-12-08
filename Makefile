ROOT_DIR := $(CURDIR)
MACOS_BUILD := $(ROOT_DIR)/apps/macos/.build

.PHONY: macos-build macos-test macos-run macos-app-prod macos-app-debug macos-install-prod macos-install-debug macos-install-all mobile-test mobile-ios mobile-ios-prod mobile-ios-debug mobile-ios-install-prod mobile-ios-install-debug mobile-ios-install-all mobile-android mobile-android-prod mobile-android-debug mobile-android-install-prod mobile-android-install-debug mobile-android-install-all protocol-check secrets-check docker-checks ci ci-docker clean

macos-build:
	./scripts/macos-swift.sh build

macos-test:
	./scripts/macos-swift.sh test

macos-run:
	./scripts/macos-swift.sh run MacroDeckApp

macos-app-prod macos-app-debug: macos-app-%:
	./scripts/package-macos-app.sh $*

macos-install-prod macos-install-debug: macos-install-%:
	./scripts/package-macos-app.sh $* --install

macos-install-all: macos-install-prod macos-install-debug

mobile-test:
	cd apps/mobile && flutter analyze && flutter test

mobile-ios:
	cd apps/mobile && flutter build ios --simulator --no-codesign

mobile-ios-prod mobile-ios-debug: mobile-ios-%:
	./scripts/install-ios-app.sh $* --build-only

mobile-ios-install-prod mobile-ios-install-debug: mobile-ios-install-%:
	./scripts/install-ios-app.sh $*

mobile-ios-install-all: mobile-ios-install-prod mobile-ios-install-debug

mobile-android:
	./scripts/install-android-app.sh debug --mode debug --build-only

mobile-android-prod mobile-android-debug: mobile-android-%:
	./scripts/install-android-app.sh $* --build-only

mobile-android-install-prod mobile-android-install-debug: mobile-android-install-%:
	./scripts/install-android-app.sh $*

mobile-android-install-all: mobile-android-install-prod mobile-android-install-debug

protocol-check:
	@if command -v pytest >/dev/null 2>&1; then \
		PYTHONDONTWRITEBYTECODE=1 pytest; \
	elif python3 -m pytest --version >/dev/null 2>&1; then \
		PYTHONDONTWRITEBYTECODE=1 python3 -m pytest; \
	else \
		echo "Note: install pytest (brew install pytest) for unified .agents test execution; falling back to unittest."; \
		PYTHONDONTWRITEBYTECODE=1 python3 .agents/skills/protocol-sync/scripts/test_validate_protocol.py && \
		PYTHONDONTWRITEBYTECODE=1 python3 .agents/scripts/test_secrets_pre_tool_guard.py && \
		PYTHONDONTWRITEBYTECODE=1 python3 .agents/skills/security-hygiene/scripts/test_validate_security.py; \
	fi
	python3 .agents/skills/protocol-sync/scripts/validate_protocol.py --strict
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
	@if ! command -v docker >/dev/null 2>&1; then \
		if [ "$(DOCKER_REQUIRED)" = "1" ]; then \
			echo "Error: Docker is not installed or not on PATH. Install Docker Desktop (https://www.docker.com/products/docker-desktop/) or OrbStack, start it, then re-run 'make docker-checks'." >&2; \
			exit 1; \
		fi; \
		echo "Note: Docker is not installed or not on PATH; falling back to local protocol-check and secrets-check (set DOCKER_REQUIRED=1 to require Docker)."; \
		$(MAKE) --no-print-directory protocol-check secrets-check; \
	elif ! docker info >/dev/null 2>&1; then \
		if [ "$(DOCKER_REQUIRED)" = "1" ]; then \
			echo "Error: Docker daemon is not running. Start Docker Desktop or OrbStack, then re-run 'make docker-checks'." >&2; \
			exit 1; \
		fi; \
		echo "Note: Docker daemon is not running; falling back to local protocol-check and secrets-check (set DOCKER_REQUIRED=1 to require Docker)."; \
		$(MAKE) --no-print-directory protocol-check secrets-check; \
	else \
		set -e; \
		docker compose -f docker-compose.ci.yml run --rm --build protocol; \
		tmp_log="$$(mktemp)"; \
		trap 'rm -f "$$tmp_log"' EXIT INT TERM; \
		if [ -f .git ]; then \
			GIT_COMMON_DIR="$$(git rev-parse --path-format=absolute --git-common-dir)"; \
			test -n "$$GIT_COMMON_DIR" || { echo "Failed to resolve GIT_COMMON_DIR." >&2; exit 1; }; \
			export GIT_COMMON_DIR; \
			docker compose -f docker-compose.ci.yml -f docker-compose.ci.worktree.yml run --rm secrets >"$$tmp_log" 2>&1 || { rc=$$?; cat "$$tmp_log"; exit $$rc; }; \
		else \
			docker compose -f docker-compose.ci.yml run --rm secrets >"$$tmp_log" 2>&1 || { rc=$$?; cat "$$tmp_log"; exit $$rc; }; \
		fi; \
		cat "$$tmp_log"; \
		if grep -qE '(^|[[:space:]])0 commits scanned\.|fatal: not a git repository' "$$tmp_log"; then \
			echo "Error: gitleaks failed to scan git history (0 commits scanned)." >&2; \
			exit 1; \
		fi; \
	fi

ci: protocol-check secrets-check macos-build macos-test mobile-test

ci-docker: docker-checks macos-build macos-test mobile-test

clean:
	rm -rf "$(MACOS_BUILD)" apps/mobile/build
