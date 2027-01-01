BLOOD ?= blood
BIN ?= fg-unpack
ANDROID_BIN ?= $(BIN)-android-arm64
ENTRY ?= fgunpack.main

.PHONY: all build build-android dev check lint test verify integration benchmark clean

all: build

build:
	$(BLOOD) build $(ENTRY) --release -o $(BIN)

build-android:
	@if [ -z "$(ANDROID_NDK_HOME)" ]; then \
		echo "error: ANDROID_NDK_HOME is not set (set it to an Android NDK with API 28+)" >&2; \
		exit 1; \
	fi
	ANDROID_NDK_HOME="$(ANDROID_NDK_HOME)" BLOOD_CPU=generic $(BLOOD) build $(ENTRY) --release --target android-arm64 -o $(ANDROID_BIN)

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
	rm -f $(BIN) $(ANDROID_BIN)
	rm -rf dist out .blood
