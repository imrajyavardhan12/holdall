# Common tasks. Run `make help` for the list.

# Use full Xcode even when xcode-select points at the Command Line Tools.
ifeq ($(findstring CommandLineTools,$(shell xcode-select -p 2>/dev/null)),CommandLineTools)
export DEVELOPER_DIR := /Applications/Xcode.app/Contents/Developer
endif

DERIVED_DATA := .build/DerivedData
# Debug builds have a bundle ID, name and sandbox container of their own, so they run beside the installed copy
# without touching its shelves.
APP := $(DERIVED_DATA)/Build/Products/Debug/HoldallDebug.app
DEBUG_ID := io.github.imrajyavardhan12.Holdall.debug
INSTALLED_ID := io.github.imrajyavardhan12.Holdall
PACKAGE := Packages/HoldallKit
XCODEBUILD := xcodebuild -project Holdall.xcodeproj -scheme Holdall -quiet

.PHONY: help project build release test run install quit-installed lint format clean qa-tools icon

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
	@echo "make qa-tools Build the input driver and drag source for scripted QA (.build/qa)"
	@echo "make icon     Draw the app icon set again from Scripts/icon/render.swift"
	@echo "make clean    Remove build output"

project:
	xcodegen generate --quiet

build: project
	$(XCODEBUILD) -configuration Debug -derivedDataPath $(DERIVED_DATA) build

release: project
	$(XCODEBUILD) -configuration Release -derivedDataPath .build/Release build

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
	swift format lint --strict --recursive App/Sources $(PACKAGE)/Sources $(PACKAGE)/Tests Scripts

format:
	swift format --in-place --recursive App/Sources $(PACKAGE)/Sources $(PACKAGE)/Tests Scripts

qa-tools:
	mkdir -p .build/qa
	xcrun swiftc -O Scripts/qa/input.swift -o .build/qa/holdall-qa-input
	xcrun swiftc -O Scripts/qa/dragsource.swift -o .build/qa/holdall-qa-dragsource

icon:
	xcrun swift Scripts/icon/render.swift App/Assets.xcassets/AppIcon.appiconset

clean:
	rm -rf .build Holdall.xcodeproj $(PACKAGE)/.build
	git worktree prune
