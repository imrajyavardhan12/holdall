# Common tasks. Run `make help` for the list.

# Use full Xcode even when xcode-select points at the Command Line Tools.
ifeq ($(findstring CommandLineTools,$(shell xcode-select -p 2>/dev/null)),CommandLineTools)
export DEVELOPER_DIR := /Applications/Xcode.app/Contents/Developer
endif

DERIVED_DATA := .build/DerivedData
# Debug builds have a bundle ID, name and sandbox container of their own, so they run beside the installed copy
# without touching its shelves.
APP := $(DERIVED_DATA)/Build/Products/Debug/HoldallDebug.app
DEBUG_ID := io.github.imrajyavardhan12.Holdall.dev
INSTALLED_ID := io.github.imrajyavardhan12.Holdall
# A signed build for end-to-end Shortcuts checks. Its own bundle ID, since signing locks a sandbox container against
# everything but the app, for good (ADR 0018): Debug builds stay ad-hoc so their container stays readable.
QA_SIGNED_ID := io.github.imrajyavardhan12.Holdall.qasigned
# Passed by `make install`: Shortcuts actions need a team. Empty builds ad-hoc.
SIGNING_TEAM ?=
PACKAGE := Packages/HoldallKit
XCODEBUILD := xcodebuild -project Holdall.xcodeproj -scheme Holdall -quiet

.PHONY: help project build release test run install quit-installed lint format clean qa-tools qa-signed icon check-app dist \
	release-prepare

help:
	@echo "make project  Generate Holdall.xcodeproj from project.yml"
	@echo "make build    Build the app (Debug)"
	@echo "make release  Build the app (Release)"
	@echo "make test     Run package unit tests"
	@echo "make run      Build and launch the Debug app"
	@echo "make install  Check and build the last commit (Release) into ~/Applications, and relaunch it"
	@echo "make quit-installed  Quit the installed copy normally, if it is running"
	@echo "make lint     Check formatting"
	@echo "make format   Fix formatting"
	@echo "make check-app Build the Debug app and run its scripted checks (CHECKS=\"pin links\" for some)"
	@echo "make qa-tools Build the input driver and drag source for scripted QA (.build/qa)"
	@echo "make qa-signed Build a team-signed test copy with its own bundle ID, for Shortcuts checks (.build/QASigned)"
	@echo "make icon     Draw the app icon set again from Scripts/icon/render.swift"
	@echo "make dist     Package the last commit as a release would be, and verify it (.build/dist)"
	@echo "make release-prepare VERSION=0.4.0  Set the version and the changelog for a release (docs/RELEASING.md)"
	@echo "make clean    Remove build output"

project:
	xcodegen generate --quiet

# The rescan is for the Services menu: macOS keeps sending a service to the bundle ID it first saw declare it.
build: project
	$(XCODEBUILD) -configuration Debug -derivedDataPath $(DERIVED_DATA) build
	-/System/Library/CoreServices/pbs -update

release: project
	$(XCODEBUILD) -configuration Release -derivedDataPath .build/Release build \
		$(if $(SIGNING_TEAM),"CODE_SIGN_IDENTITY=Apple Development" DEVELOPMENT_TEAM=$(SIGNING_TEAM))

# Only CI's copy is published; this one is for trying the packaging (ADR 0025).
dist:
	Scripts/release/package.sh
	Scripts/release/verify.sh

release-prepare:
	Scripts/release/prepare.sh "$(VERSION)"

test:
	swift test --package-path $(PACKAGE)

# Both copies would react to the same shake, so the installed one is quit too.
run: build
	Scripts/quit-app.sh $(DEBUG_ID)
	Scripts/quit-app.sh $(INSTALLED_ID) "Quitting the installed Holdall; \`open ~/Applications/Holdall.app\` brings it back."
	open $(APP)

quit-installed:
	Scripts/quit-app.sh $(INSTALLED_ID)

install:
	Scripts/install.sh

lint:
	swift format lint --strict --recursive App/Sources App/ShareExtension $(PACKAGE)/Sources $(PACKAGE)/Tests Scripts

format:
	swift format --in-place --recursive App/Sources App/ShareExtension $(PACKAGE)/Sources $(PACKAGE)/Tests Scripts

# Shelves open on screen and it beeps; the installed copy keeps running.
check-app: build
	Scripts/qa/check-app.sh $(APP) $(DEBUG_ID) $(CHECKS)

qa-tools:
	mkdir -p .build/qa
	xcrun swiftc -O Scripts/qa/input.swift -o .build/qa/holdall-qa-input
	xcrun swiftc -O Scripts/qa/dragsource.swift -o .build/qa/holdall-qa-dragsource

qa-signed: project
	@team=$$(Scripts/signing-team.sh); \
	if [ -z "$$team" ]; then echo "No single Apple Development identity in the keychain."; exit 1; fi; \
	$(XCODEBUILD) -configuration Debug -derivedDataPath .build/QASigned build \
		HOLDALL_APP_ID=$(QA_SIGNED_ID) APP_URL_SCHEME=holdall-qa-signed \
		"APP_DISPLAY_NAME=Holdall QA Signed" "CODE_SIGN_IDENTITY=Apple Development" DEVELOPMENT_TEAM=$$team

icon:
	xcrun swift Scripts/icon/render.swift App/Assets.xcassets/AppIcon.appiconset

clean:
	rm -rf .build Holdall.xcodeproj $(PACKAGE)/.build
	git worktree prune
