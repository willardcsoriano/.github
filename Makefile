# The make contract (docs/adr/0001-make-contract-ci.md): every repo exposes
# help, lint, test, e2e and ci, and CI runs `make ci` through the shared
# make-ci.yml. This repo's own Makefile, run by its own ci.yml.

SHELL := bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help
MAKEFLAGS += --no-builtin-rules

# Pinned tools live in .tools/ (gitignored), downloaded checksum-verified.
TOOLS := .tools
ACTIONLINT_VERSION := 1.7.12
# actionlint's release asset for this machine, e.g. linux_amd64, darwin_arm64.
ACTIONLINT_OS := $(shell uname -s | tr A-Z a-z)
ACTIONLINT_ARCH := $(subst x86_64,amd64,$(subst aarch64,arm64,$(shell uname -m)))
SHA256 := $(if $(shell command -v sha256sum),sha256sum,shasum -a 256)
ACTIONLINT := $(TOOLS)/actionlint-$(ACTIONLINT_VERSION)
PNPM := corepack pnpm
# CI runners need Playwright's system libraries installed (with sudo); a
# workstation is expected to have them already.
PLAYWRIGHT_DEPS := $(if $(CI),--with-deps,)

.PHONY: help lint test e2e ci clean

help: ## List the targets
	@awk 'BEGIN { FS = ":.*## " } /^[a-zA-Z0-9_-]+:.*## / { printf "  %-8s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

lint: $(ACTIONLINT) ## Hygiene (conflict markers, file sizes), shellcheck, actionlint
	bash .github/scripts/hygiene.sh
	git ls-files -z --cached --others --exclude-standard -- '*.sh' '*.bash' 'scripts/testdata/bin/*' | xargs -0 -r shellcheck
	$(ACTIONLINT)

test: ## Table and fixture tests for the shared scripts (no network)
	bash .github/scripts/label-issue.test.sh
	bash .github/scripts/hygiene.test.sh
	bash .github/scripts/install-tools.test.sh
	bash scripts/lib/conventions.test.sh
	bash scripts/adopt-repo.test.sh

e2e: ## Playwright against the fixture page, exercising make-ci.yml's e2e stage
	$(PNPM) install --frozen-lockfile
	$(PNPM) exec playwright install $(PLAYWRIGHT_DEPS) chromium
	$(PNPM) exec playwright test

ci: lint test e2e ## Everything CI runs

clean: ## Remove downloaded tools and test output
	rm -rf $(TOOLS) playwright-report test-results

$(ACTIONLINT):
	mkdir -p $(TOOLS)
	base=https://github.com/rhysd/actionlint/releases/download/v$(ACTIONLINT_VERSION); \
	tarball=actionlint_$(ACTIONLINT_VERSION)_$(ACTIONLINT_OS)_$(ACTIONLINT_ARCH).tar.gz; \
	tmp=$$(mktemp -d); trap 'rm -rf "$$tmp"' EXIT; \
	curl -sSfL -o "$$tmp/$$tarball" "$$base/$$tarball"; \
	curl -sSfL -o "$$tmp/sums.txt" "$$base/actionlint_$(ACTIONLINT_VERSION)_checksums.txt"; \
	(cd "$$tmp" && grep " $$tarball\$$" sums.txt | $(SHA256) -c -); \
	tar -xzf "$$tmp/$$tarball" -C "$$tmp" actionlint; \
	mv "$$tmp/actionlint" $@
