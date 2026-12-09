# IronFlare Build, Verification & Benchmark Makefile
# Pure LLVM IR (.ll) and MLIR (.mlir) toolchain orchestration.

LLVM_BIN ?= /opt/homebrew/opt/llvm/bin

LLVM_AS        := $(LLVM_BIN)/llvm-as
OPT            := $(LLVM_BIN)/opt
LLC            := $(LLVM_BIN)/llc
MLIR_OPT       := $(LLVM_BIN)/mlir-opt
MLIR_TRANSLATE := $(LLVM_BIN)/mlir-translate
CLANG          := $(LLVM_BIN)/clang

BUILD_DIR := build
BIN_DIR   := $(BUILD_DIR)/bin
OBJ_DIR   := $(BUILD_DIR)/obj

KERNEL_LL := $(wildcard trusted/kernel/*.ll)
ENGINE_LL := $(wildcard engine/solver/*.ll)
ALL_LL    := $(KERNEL_LL) $(ENGINE_LL) $(wildcard tests/*.ll)
ALL_MLIR  := $(wildcard trusted/semantics/*.mlir trusted/ir/*.mlir engine/vcgen/*.mlir engine/passes/*.mlir)

.PHONY: all verify verify-ll verify-mlir test bench clean

all: verify test

$(BUILD_DIR) $(BIN_DIR) $(OBJ_DIR):
	@mkdir -p $@

verify: verify-ll verify-mlir

verify-ll:
	@for f in $(ALL_LL); do \
		echo "[verify-ll] $$f"; \
		"$(LLVM_AS)" "$$f" -o /dev/null && \
		"$(OPT)" -passes=verify -disable-output "$$f"; \
	done

verify-mlir:
	@for f in $(ALL_MLIR); do \
		echo "[verify-mlir] $$f"; \
		"$(MLIR_OPT)" "$$f" \
			--convert-scf-to-cf \
			--convert-cf-to-llvm \
			--convert-arith-to-llvm \
			--convert-func-to-llvm \
			--convert-memref-to-llvm \
			--reconcile-unrealized-casts \
		| "$(MLIR_TRANSLATE)" --mlir-to-llvmir \
		| "$(OPT)" -passes=verify -disable-output; \
	done

$(OBJ_DIR)/arena.o: trusted/kernel/arena.ll | $(OBJ_DIR)
	"$(OPT)" -O3 $< -o $(OBJ_DIR)/arena.bc
	"$(LLC)" -O3 -filetype=obj $(OBJ_DIR)/arena.bc -o $@

$(OBJ_DIR)/test_arena.o: tests/test_arena.ll | $(OBJ_DIR)
	"$(OPT)" -O3 $< -o $(OBJ_DIR)/test_arena.bc
	"$(LLC)" -O3 -filetype=obj $(OBJ_DIR)/test_arena.bc -o $@

$(BIN_DIR)/test_arena: $(OBJ_DIR)/arena.o $(OBJ_DIR)/test_arena.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

test: $(BIN_DIR)/test_arena
	@echo "[test] Running Ring-0 arena unit & stress test..."
	@$(BIN_DIR)/test_arena
	@echo "[test] PASS: test_arena"

bench: $(BIN_DIR)/test_arena
	@echo "[bench] Measuring Ring-0 arena (65,536 inserts + 65,536 deduplicated lookups + overflow check):"
	@/usr/bin/time -l $(BIN_DIR)/test_arena

clean:
	rm -rf $(BUILD_DIR)
