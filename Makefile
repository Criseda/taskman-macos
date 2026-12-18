# SPDX-License-Identifier: GPL-3.0-only
# TaskMan build entry points (AGENTS.md "Commands"). See SPEC.md §5 for the budgets `make bench` enforces.
SWIFT ?= swift
CONFIGURATION ?= Release
DERIVED_DATA := build/DerivedData
APP := $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/TaskMan.app
LINT_PATHS := App Sources Tests Package.swift

.PHONY: build run test lint format bench bench-1hz clean

## The app, ad-hoc signed (CONFIGURATION=Debug for a debug build).
build:
	xcodebuild -project TaskMan.xcodeproj -scheme TaskMan -configuration $(CONFIGURATION) \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED_DATA) build

run: build
	open "$(APP)"

test:
	$(SWIFT) test

## Fails on any formatting finding; `make format` fixes most of them.
lint:
	$(SWIFT) format lint --strict --recursive --parallel $(LINT_PATHS)

format:
	$(SWIFT) format --in-place --recursive --parallel $(LINT_PATHS)

## Budgets. Today only P5 is wired up; the full harness and bench.json arrive with ticket 12.
## P5 is defined on back-to-back passes (SPEC.md §5).
bench:
	$(SWIFT) build -c release --product taskman-bench
	.build/release/taskman-bench 200 0

## Information only: one pass a second, the app's real rhythm (its CPU cost is budgeted by P3).
bench-1hz:
	$(SWIFT) build -c release --product taskman-bench
	.build/release/taskman-bench 30 1000

clean:
	$(SWIFT) package clean
	rm -rf .build build
