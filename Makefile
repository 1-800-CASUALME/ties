# `make` runs each recipe line in its own shell, and a pipeline's exit status is its LAST
# command — so a bare `xcodebuild ... | tail -20` reports success on a failed build and CI
# goes green. `set -o pipefail` in the recipe makes the pipeline fail when xcodebuild does.
# (`.SHELLFLAGS` would be tidier, but macOS ships GNU Make 3.81, which ignores it.)
SHELL := /bin/bash

# Extra xcodebuild arguments, e.g. `make build XCODEBUILD_FLAGS="-jobs 3"` on a Mac that is
# busy with something else. CI passes nothing.
XCODEBUILD_FLAGS ?=

.PHONY: gen build test run clean install
gen:
	xcodegen generate
build: gen
	set -o pipefail; xcodebuild -project Ties.xcodeproj -scheme Ties -configuration Debug -derivedDataPath build/DerivedData $(XCODEBUILD_FLAGS) build | tail -20
test:
	cd TiesCore && swift test
# Builds a Release copy from this checkout, signs it with your own certificate if this Mac has
# one, and puts it in /Applications. scripts/install.sh says what it does and how it signed.
install:
	scripts/install.sh
run: build
	open build/DerivedData/Build/Products/Debug/Ties.app
clean:
	rm -rf build Ties.xcodeproj TiesCore/.build

# The MCP server is a separate SwiftPM product, not part of the Xcode target, so it has to be
# built and copied in by hand. Copying into the app breaks the seal xcodebuild left, and an app
# that fails `codesign --verify` gets no Full Disk Access at all, so the bundle is re-signed
# ad-hoc afterwards — with `--entitlements`, because `--force` re-signs from scratch and would
# otherwise drop Contacts and network access. Expect to re-grant Full Disk Access: an ad-hoc
# signature has a new identity every time, which the README already warns about.
# `run` gains this as a prerequisite here rather than up at the `run` rule itself: a target can
# collect prerequisites from more than one rule, and keeping the whole addition in one place at
# the end of the file keeps it out of everyone else's way.
.PHONY: mcp
run: mcp
DEBUG_APP := build/DerivedData/Build/Products/Debug/Ties.app
SIGN_ADHOC := codesign --force --sign - --entitlements Ties/Ties.entitlements
mcp:
	cd TiesCore && swift build -c release --product ties-mcp
	@if [ -d "$(DEBUG_APP)" ]; then \
	  cp TiesCore/.build/release/ties-mcp "$(DEBUG_APP)/Contents/MacOS/ties-mcp"; \
	  $(SIGN_ADHOC) "$(DEBUG_APP)/Contents/MacOS/ties-mcp"; \
	  $(SIGN_ADHOC) "$(DEBUG_APP)"; \
	  codesign --verify --strict --deep "$(DEBUG_APP)"; \
	  echo "ties-mcp -> $(DEBUG_APP)/Contents/MacOS/ties-mcp"; \
	else \
	  mkdir -p "$$HOME/Library/Application Support/Ties/bin"; \
	  cp TiesCore/.build/release/ties-mcp "$$HOME/Library/Application Support/Ties/bin/ties-mcp"; \
	  echo "ties-mcp -> $$HOME/Library/Application Support/Ties/bin/ties-mcp"; \
	fi

.PHONY: bench-routing
bench-routing:
	set -o pipefail; cd TiesCore && swift test --filter RoutingBench 2>&1 | grep -E "bench:|passed|failed"
