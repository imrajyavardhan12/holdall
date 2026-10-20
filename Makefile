# Common tasks. Run `make help` for the list.

# Use full Xcode even when xcode-select points at the Command Line Tools.
ifeq ($(findstring CommandLineTools,$(shell xcode-select -p 2>/dev/null)),CommandLineTools)
export DEVELOPER_DIR := /Applications/Xcode.app/Contents/Developer
endif

DERIVED_DATA := .build/DerivedData
APP := $(DERIVED_DATA)/Build/Products/Debug/Holdall.app
PACKAGE := Packages/HoldallKit

.PHONY: help project build test run lint format clean qa-tools

help:
	@echo "make project  Generate Holdall.xcodeproj from project.yml"
	@echo "make build    Build the app (Debug)"
	@echo "make test     Run package unit tests"
	@echo "make run      Build and launch the app"
	@echo "make lint     Check formatting"
	@echo "make format   Fix formatting"
	@echo "make qa-tools Build the input driver and drag source for scripted QA (.build/qa)"
	@echo "make clean    Remove build output"

project:
	xcodegen generate --quiet

build: project
	xcodebuild -project Holdall.xcodeproj -scheme Holdall -configuration Debug \
		-derivedDataPath $(DERIVED_DATA) -quiet build

test:
	swift test --package-path $(PACKAGE)

# Quits a running Holdall normally, so its open shelves are archived; a force-quit would lose them, and storage
# cleanup could then delete their item copies.
run: build
	@if pgrep -xq Holdall; then \
		osascript -e 'tell application "Holdall" to quit'; \
		for i in $$(seq 50); do pgrep -xq Holdall || break; sleep 0.2; done; \
	fi
	@if pgrep -xq Holdall; then echo "Holdall is still running: quit it, then run again." >&2; exit 1; fi
	open $(APP)

lint:
	swift format lint --strict --recursive App/Sources $(PACKAGE)/Sources $(PACKAGE)/Tests Scripts

format:
	swift format --in-place --recursive App/Sources $(PACKAGE)/Sources $(PACKAGE)/Tests Scripts

qa-tools:
	mkdir -p .build/qa
	xcrun swiftc -O Scripts/qa/input.swift -o .build/qa/holdall-qa-input
	xcrun swiftc -O Scripts/qa/dragsource.swift -o .build/qa/holdall-qa-dragsource

clean:
	rm -rf .build Holdall.xcodeproj $(PACKAGE)/.build
