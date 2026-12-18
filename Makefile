CABAL := cabal --config-file=/dev/null
SOURCES = $(shell find app src test -name '*.hs' 2>/dev/null)
TEST = $(CABAL) test --offline checks --test-show-details=direct

.PHONY: build run test test-unit test-property test-integration lint check clean fmt fmt-check help

build:
	$(CABAL) build --offline exe:yolo

run: build
	@"$$($(CABAL) list-bin exe:yolo)" $(ARGS)

test:
	$(TEST)

test-unit test-property test-integration:
	$(TEST) --test-option=$(@:test-%=%)

fmt:
	fourmolu --mode inplace $(SOURCES)

fmt-check:
	fourmolu --mode check $(SOURCES)

lint:
	reuse lint

check: build test fmt-check lint

clean:
	$(CABAL) clean

help:
	@echo 'build | run ARGS="..." | test | test-unit | test-property | test-integration'
	@echo 'check | fmt | fmt-check | lint | clean'
	@echo "test-lifecycle | stress SEED=42 ITERATIONS=100 | bench PROFILES='repos:10 files:10000' REPEATS=3"

.PHONY: test-lifecycle
test-lifecycle: build
	PATH="$$(dirname "$$($(CABAL) list-bin exe:yolo)"):$$PATH" runghc -XOverloadedStrings -XBangPatterns -isrc test/Lifecycle.hs

PROFILES ?= repos:10 repos:100 files:10000
REPEATS ?= 3
.PHONY: bench
bench:
	@$(MAKE) --no-print-directory build >&2
	@PATH="$$(dirname "$$($(CABAL) list-bin exe:yolo)"):$$PATH" python3 test/audit/bench.py --profiles $(PROFILES) --repeats $(REPEATS)

SEED ?= 42
ITERATIONS ?= 100
.PHONY: stress
stress: build
	@PATH="$$(dirname "$$($(CABAL) list-bin exe:yolo)"):$$PATH" python3 test/audit/stress.py --seed $(SEED) --iterations $(ITERATIONS)
