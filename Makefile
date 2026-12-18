CABAL := cabal --config-file=/dev/null

.PHONY: build run test lint check clean

build:
	$(CABAL) build --offline exe:yolo

run: build
	@"$$($(CABAL) list-bin exe:yolo)"

test: build
	@"$$($(CABAL) list-bin exe:yolo)" > dist-newstyle/output.txt
	@printf "Hello, World!\n" | diff -u - dist-newstyle/output.txt

lint:
	reuse lint

check: test lint

clean:
	cabal clean
