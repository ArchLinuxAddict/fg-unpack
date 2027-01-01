BLOOD ?= blood
BIN ?= fg-unpack
ENTRY ?= fgunpack.main

.PHONY: all build dev check lint test verify integration benchmark clean

all: build

build:
	$(BLOOD) build $(ENTRY) --release -o $(BIN)

dev:
	$(BLOOD) build $(ENTRY) --dev -o $(BIN)

check:
	$(BLOOD) check

lint:
	$(BLOOD) lint

test:
	$(BLOOD) test

verify:
	@if [ -x scripts/verify.sh ]; then \
		./scripts/verify.sh; \
	else \
		bash scripts/verify.sh; \
	fi

integration:
	@if [ -x scripts/integration.sh ]; then \
		./scripts/integration.sh; \
	else \
		bash scripts/integration.sh; \
	fi

benchmark:
	@if [ -x scripts/benchmark.sh ]; then \
		./scripts/benchmark.sh; \
	else \
		bash scripts/benchmark.sh; \
	fi

clean:
	rm -f $(BIN)
	rm -rf dist out .blood
