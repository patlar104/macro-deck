ROOT_DIR := $(CURDIR)
MACOS_BUILD := $(ROOT_DIR)/apps/macos/.build

.PHONY: macos-build macos-test macos-run macos-app-prod macos-app-debug macos-install-prod macos-install-debug macos-install-all mobile-test mobile-ios mobile-ios-prod mobile-ios-debug mobile-ios-install-prod mobile-ios-install-debug mobile-ios-install-all protocol-check secrets-check docker-checks ci ci-docker clean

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
