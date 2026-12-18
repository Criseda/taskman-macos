# SPDX-License-Identifier: GPL-3.0-only
# TaskMan build entry points. See SPEC.md §5 for the budgets `make bench` enforces.
SWIFT ?= swift

.PHONY: build test bench bench-1hz clean

build:
	$(SWIFT) build -c release

test:
	$(SWIFT) test

## Budgets. Phase 0: only P5 is wired up; the other rows arrive with the app (Phases 2–5).
## P5 is defined on back-to-back passes (SPEC.md §5).
bench:
	$(SWIFT) build -c release --product taskman-bench
	.build/release/taskman-bench 200 0

## Informational: one pass a second, the app's real rhythm (its CPU cost is budgeted by P3).
bench-1hz:
	$(SWIFT) build -c release --product taskman-bench
	.build/release/taskman-bench 30 1000

clean:
	$(SWIFT) package clean
	rm -rf .build
