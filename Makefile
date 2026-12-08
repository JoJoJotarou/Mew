# Single entry point for people, agents and CI. Logic lives in scripts/;
# targets only orchestrate. Run `make help` for the list.

SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help
# Steps run in the order they are listed (make ci); make -j would run smoke against the
# previous build's app.
.NOTPARALLEL:

# A recipe that needs the app identity, the Xcode project or the Swift paths sources
# scripts/common.sh, which reads them and fails clearly when the project is missing.
COMMON := source scripts/common.sh

# make help lists the entry points only; help itself stays off the list, which `make`
# alone still prints.
.PHONY: help
help:
	@awk '/^##@/ { printf "\n%s\n", substr($$0, 5) } /^([a-z-]+):.*## / { match($$0, /^([a-z-]+)/); target = substr($$0, 1, RLENGTH); split($$0, parts, "## "); printf "  %-18s %s\n", target, parts[2] }' $(MAKEFILE_LIST)

##@ Start

.PHONY: setup
setup: doctor ## Check the toolchain and install git hooks (once per clone)
	lefthook install

.PHONY: status
status: ## Where the project stands and what comes next
	scripts/setup/status.sh

.PHONY: run
run: ## Build and run the debug app; ARGS="..."
	scripts/dev/run.sh $(ARGS)

##@ Develop

# The view render tests write .build/renders/; clear the last run's on an unfiltered
# run, so a removed test leaves no image behind. FILTER narrows the run to the suites
# its regex matches (`make test FILTER=Settings`) and keeps existing renders. The import
# check fails on an import of a module the target does not declare, as Package.swift's
# dependencies would otherwise be enforced only by build order.
.PHONY: test
test: ## Unit and render tests, in seconds; FILTER=<regex>
	$(if $(FILTER),,rm -rf .build/renders)
	swift test --explicit-target-dependency-import-check error $(if $(FILTER),--filter '$(FILTER)')

.PHONY: bench
bench: ## Run CoreSession and logic benchmarks
	MEW_BENCH=1 swift test --explicit-target-dependency-import-check error --filter 'CoreSessionBenchmarks'

# The controller API has no version, so contract tests start the pinned core as this user,
# with every proxy server and test URL on 127.0.0.1, and compare its responses with
# Tests/Domains/MihomoTests/Fixtures/; RECORD=1 (only 1) rewrites them. The app's client, and
# the app's way of running the core (with the pinned GEO data in MEW_GEO), are tested against
# the same core. Not part of make ci; CI runs it after make ci.
.PHONY: test-core
test-core: ## Contract, client and core-process tests against the pinned mihomo core; RECORD=1 re-records
	core=$$(scripts/dev/fetch-runtime.sh) && $(COMMON) && \
		MEW_CORE="$$core" MEW_CORE_VERSION="$$MIHOMO_VERSION" MEW_GEO="$$ROOT/.build/runtime/geo-$$GEO_COMMIT" \
		MEW_RECORD="$(if $(filter 1,$(RECORD)),1)" \
		swift test --explicit-target-dependency-import-check error \
		--filter 'MihomoContractTests|LiveMihomoClientTests|LiveMihomoStreamsTests|PinnedCoreProcessTests'

.PHONY: fmt
fmt: ## Format Swift sources
	$(COMMON) && swift format format --in-place --recursive --parallel "$${SWIFT_PATHS[@]}"

.PHONY: lint
lint: ## Formatting and the project's rules
	scripts/dev/lint.sh

# Scaffolding a feature is how a person adds one: the script writes the files, declares
# the targets and the scheme entry, and prints the two lines that wire it. NAME is the
# area (Library), CORES the targets its code uses ("Platform").
.PHONY: feature
feature: ## Add a <Name>Feature target; NAME=<Area> CORES="..."
	@[[ -n "$(strip $(NAME))" ]] || { echo 'usage: make feature NAME=<Area> [CORES="<Core> ..."]' >&2; exit 1; }
	scripts/dev/add-feature.sh $(strip $(NAME)) $(strip $(CORES))

.PHONY: ci
ci: lint test lint-assets build smoke ## The definition of done: lint, test, assets, build, smoke

# Steps of make ci, kept for rerunning one by hand; make help leaves them out.
# actool runs through a long-lived ibtoold, too slow and flaky for the lint loop.
.PHONY: lint-assets
lint-assets:
	scripts/dev/lint-assets.sh

.PHONY: build
build:
	scripts/dev/build-debug-app.sh

.PHONY: smoke
smoke:
	scripts/dev/smoke-test-app.sh $(APP)

# UI tests drive the real mouse and keyboard on this Mac, so they stay out of
# `make test` and `make ci`; GitHub CI runs them. The result bundle holds the failure
# screenshots; xcodebuild refuses to overwrite one, so the last run's goes first.
UI_TEST_RESULTS := .build/UITests.xcresult
.PHONY: test-ui
test-ui: ## UI tests; they take over the mouse and keyboard
	rm -rf $(UI_TEST_RESULTS)
	scripts/dev/fetch-runtime.sh >/dev/null
	$(COMMON) && xcodebuild test -quiet -project "$$XCODE_PROJECT" -scheme "$$XCODE_SCHEME_NAME" \
		-derivedDataPath "$$DERIVED_DATA" -destination "platform=macOS,arch=$$(uname -m)" \
		-resultBundlePath $(UI_TEST_RESULTS) \
		-only-testing:AppUITests

.PHONY: doctor
doctor: ## Check Xcode, tools and signing identity
	scripts/setup/doctor.sh

.PHONY: clean
clean: ## Remove build output
	rm -rf .build dist

##@ Repository and release

.PHONY: github-settings
github-settings: ## Merge rules, branch protection and security settings
	scripts/setup/github-settings.sh

.PHONY: sparkle-key
sparkle-key: ## Create or restore the update-signing key (once per app); RESTORE=<file>
	scripts/setup/sparkle-key.sh $(if $(strip $(RESTORE)),restore '$(strip $(RESTORE))',create)

# set -e in the loop: macOS's make 3.81 ignores .SHELLFLAGS, and a failed arm64 build
# must not hide behind a passing x86_64 one.
.PHONY: release
release: ## Build DMGs, appcasts and dSYMs into dist/ (publish writes SHA256SUMS)
	rm -rf dist
	set -e; for arch in arm64 x86_64; do \
		scripts/release/build.sh "$$arch"; \
		scripts/release/appcast.sh "$$arch"; \
	done
