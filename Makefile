# OpenDiskLens — build without Xcode (Command Line Tools only).
CONFIG ?= release
APP    := build/OpenDiskLens.app

.PHONY: build bundle run run-open test verify clean install cert screenshots

build:
	swift build -c $(CONFIG)

bundle: build
	CONFIG=$(CONFIG) ./scripts/bundle.sh

# Fast dev loop: launching the app as a child of a terminal that already holds
# Full Disk Access makes it inherit that access, so you do not re-grant TCC on
# every rebuild. This hides real permission bugs, hence run-open below.
run: bundle
	$(APP)/Contents/MacOS/OpenDiskLens

# Mandatory gate before calling any change done: goes through LaunchServices,
# which requires the app's OWN Full Disk Access grant.
run-open: bundle
	open -n $(APP)

# XCTest.framework does not exist in CLT. swift-testing DOES, but it ships
# outside the default search paths, so three flags are mandatory:
#   -F        so the compiler can find Testing.swiftmodule
#   -Xlinker -F   so the linker can resolve it
#   -rpath    so dyld can find it at runtime (otherwise: "Library not loaded")
# Also: never `import Foundation` in a file that imports Testing — the
# _Testing_Foundation cross-import overlay ships with an EMPTY Modules dir.
#
# Applied ONLY when that directory exists. On a machine with full Xcode — which
# includes the GitHub Actions macOS runners — swift-testing is already on the
# default search paths, and pointing -F at a non-existent CLT directory makes
# the build fail instead of helping.
CLT_FW := /Library/Developer/CommandLineTools/Library/Developer/Frameworks
ifneq ($(wildcard $(CLT_FW)/Testing.framework),)
TEST_FLAGS := --disable-xctest \
	-Xswiftc -F -Xswiftc $(CLT_FW) \
	-Xlinker -F -Xlinker $(CLT_FW) \
	-Xlinker -rpath -Xlinker $(CLT_FW)
else
TEST_FLAGS :=
endif

test:
	swift test $(TEST_FLAGS)

# Regenerate docs/screenshots/ from the real running app.
screenshots: bundle
	./scripts/capture-screenshots.sh

verify: bundle
	@codesign --verify --strict --verbose=2 $(APP) 2>&1 | sed 's/^/  /'
	@echo "bundle size: $$(du -sh $(APP) | cut -f1)  (budget: < 15M)"

# One-time: create the stable self-signed identity so the Full Disk Access grant
# persists across rebuilds. bundle.sh picks it up automatically afterwards.
cert:
	./scripts/make-dev-cert.sh

# Note: a self-signed identity shows as CSSMERR_TP_NOT_TRUSTED and is therefore
# absent from "valid identities only" — codesign uses it regardless.
cert-status:
	@security find-identity -p codesigning | sed 's/^/  /'
	@echo "current bundle:"
	@codesign -d --requirements - $(APP) 2>&1 | grep designated | sed 's/^/  /' || echo "  (not built)"

install: bundle
	rm -rf /Applications/OpenDiskLens.app
	cp -R $(APP) /Applications/
	@echo "installed to /Applications/OpenDiskLens.app"

clean:
	swift package clean
	rm -rf build .build
