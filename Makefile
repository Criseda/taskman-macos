# SPDX-License-Identifier: GPL-3.0-only
# TaskMan build entry points (AGENTS.md "Commands"). See SPEC.md §5 for the budgets `make bench` enforces.
SWIFT ?= swift
CONFIGURATION ?= Release
DERIVED_DATA := build/DerivedData
APP := $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/TaskMan.app
# Sparkle is public: without `netrc`, Xcode asks for the GitHub password in the keychain before it downloads it. Its
# version comes from Package.resolved only.
PACKAGES := -packageAuthorizationProvider netrc -onlyUsePackageVersionsFromResolvedFile
LINT_PATHS := App Sources Tests Package.swift

.PHONY: build run test lint format bench bench-1hz release publish clean

## The app, ad-hoc signed (CONFIGURATION=Debug for a debug build).
build:
	xcodebuild -project TaskMan.xcodeproj -scheme TaskMan -configuration $(CONFIGURATION) \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED_DATA) \
		$(PACKAGES) build

run: build
	open "$(APP)"

test:
	$(SWIFT) test

## Fails on any formatting finding; `make format` fixes most of them.
lint:
	$(SWIFT) format lint --strict --recursive --parallel $(LINT_PATHS)

format:
	$(SWIFT) format --in-place --recursive --parallel $(LINT_PATHS)

## Every automated budget (P1–P7, P9, P10): writes bench.json and fails on a miss; about 8 minutes, before each release.
## `scripts/bench.sh P6 P3 P4` runs only the budgets named.
bench:
	scripts/bench.sh

## Information only: one pass a second, the app's real rhythm (its CPU cost is budgeted by P3).
bench-1hz:
	$(SWIFT) build -c release --product taskman-bench
	.build/release/taskman-bench 30 1000
	.build/release/taskman-bench --needs=processes 30 1000
	.build/release/taskman-bench --needs=processes-no-threads 30 1000
	.build/release/taskman-bench --needs=system 30 1000

## The release zip, its symbols and notes in dist/ (docs/releasing.md): make release VERSION=0.1.0
release:
	scripts/release.sh "$(VERSION)"

## Signs and publishes the draft that the Release workflow made (docs/releasing.md): make publish VERSION=0.2.0
publish:
	scripts/publish.sh "$(VERSION)"

clean:
	$(SWIFT) package clean
	rm -rf .build build dist
