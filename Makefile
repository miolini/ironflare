# IronFlare Build, Verification & Benchmark Makefile
# Pure LLVM IR (.ll) and MLIR (.mlir) toolchain orchestration.

LLVM_BIN ?= /opt/homebrew/opt/llvm/bin

LLVM_AS        := $(LLVM_BIN)/llvm-as
OPT            := $(LLVM_BIN)/opt
LLC            := $(LLVM_BIN)/llc
MLIR_OPT       := $(LLVM_BIN)/mlir-opt
MLIR_TRANSLATE := $(LLVM_BIN)/mlir-translate
CLANG          := $(LLVM_BIN)/clang

MLIR_LOWER_FLAGS := \
	--convert-scf-to-cf \
	--convert-cf-to-llvm \
	--convert-vector-to-llvm \
	--convert-arith-to-llvm \
	--convert-func-to-llvm \
	--finalize-memref-to-llvm \
	--reconcile-unrealized-casts

BUILD_DIR := build
BIN_DIR   := $(BUILD_DIR)/bin
OBJ_DIR   := $(BUILD_DIR)/obj
GEN_DIR   := $(BUILD_DIR)/gen

KERNEL_LL := $(wildcard trusted/kernel/*.ll)
IR_LL     := $(wildcard trusted/ir/*.ll)
ENGINE_LL := $(wildcard engine/solver/*.ll)
TOOL_LL   := $(wildcard tools/*.ll)
ALL_LL    := $(KERNEL_LL) $(IR_LL) $(ENGINE_LL) $(TOOL_LL) $(wildcard tests/*.ll)
ALL_MLIR  := $(wildcard trusted/semantics/*.mlir trusted/ir/*.mlir engine/vcgen/*.mlir engine/passes/*.mlir)

CORE_OBJS := \
	$(OBJ_DIR)/arena.o \
	$(OBJ_DIR)/sha256.o \
	$(OBJ_DIR)/checker.o \
	$(OBJ_DIR)/mir_v1.o \
	$(OBJ_DIR)/mir_v2.o \
	$(OBJ_DIR)/mir_validate.o \
	$(OBJ_DIR)/ssa_wp.o \
	$(OBJ_DIR)/signed_domain.o \
	$(OBJ_DIR)/tnum_domain.o \
	$(OBJ_DIR)/loop_fixpoint.o \
	$(OBJ_DIR)/bv_interval.o

.PHONY: all core verify verify-ll verify-mlir audit test bench clean

all: verify core audit test

core: $(BIN_DIR)/ironflare-core $(BIN_DIR)/ironflare-replay $(BIN_DIR)/ifmr-pack $(BIN_DIR)/ironflare-receipt

$(OBJ_DIR)/%.o: tools/%.ll | $(OBJ_DIR)
	"$(OPT)" -O3 $< -o $(OBJ_DIR)/$*.bc
	"$(LLC)" -O3 -filetype=obj $(OBJ_DIR)/$*.bc -o $@

$(BIN_DIR)/ifmr-pack: $(OBJ_DIR)/ifmr_pack.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

$(BIN_DIR)/ironflare-receipt: $(OBJ_DIR)/sha256.o $(OBJ_DIR)/receipt_emit.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

$(BIN_DIR)/ironflare-replay: $(OBJ_DIR)/arena.o $(OBJ_DIR)/sha256.o $(OBJ_DIR)/checker.o $(OBJ_DIR)/replay_main.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

$(BIN_DIR)/test_simd_vcgen: $(OBJ_DIR)/simd_interval.o $(OBJ_DIR)/test_simd_vcgen.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

$(BIN_DIR)/test_tnum_loop: $(OBJ_DIR)/arena.o $(OBJ_DIR)/sha256.o $(OBJ_DIR)/checker.o $(OBJ_DIR)/tnum_domain.o $(OBJ_DIR)/loop_fixpoint.o $(OBJ_DIR)/test_tnum_loop.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

audit:
	@./tools/anneal-audit

$(BUILD_DIR) $(BIN_DIR) $(OBJ_DIR) $(GEN_DIR):
	@mkdir -p $@

verify: verify-ll verify-mlir

verify-ll:
	@set -e; for f in $(ALL_LL); do \
		echo "[verify-ll] $$f"; \
		"$(LLVM_AS)" "$$f" -o /dev/null && \
		"$(OPT)" -passes=verify -disable-output "$$f"; \
	done

verify-mlir:
	@set -e; for f in $(ALL_MLIR); do \
		echo "[verify-mlir] $$f"; \
		bash -o pipefail -c '"$(MLIR_OPT)" "'"$$f"'" $(MLIR_LOWER_FLAGS) | "$(MLIR_TRANSLATE)" --mlir-to-llvmir | "$(OPT)" -passes=verify -disable-output'; \
	done

$(OBJ_DIR)/%.o: trusted/kernel/%.ll | $(OBJ_DIR)
	"$(OPT)" -O3 $< -o $(OBJ_DIR)/$*.bc
	"$(LLC)" -O3 -filetype=obj $(OBJ_DIR)/$*.bc -o $@

$(OBJ_DIR)/%.o: trusted/ir/%.ll | $(OBJ_DIR)
	"$(OPT)" -O3 $< -o $(OBJ_DIR)/$*.bc
	"$(LLC)" -O3 -filetype=obj $(OBJ_DIR)/$*.bc -o $@

$(OBJ_DIR)/%.o: engine/solver/%.ll | $(OBJ_DIR)
	"$(OPT)" -O3 $< -o $(OBJ_DIR)/$*.bc
	"$(LLC)" -O3 -filetype=obj $(OBJ_DIR)/$*.bc -o $@

$(OBJ_DIR)/%.o: trusted/semantics/%.mlir | $(OBJ_DIR) $(GEN_DIR)
	bash -o pipefail -c '"$(MLIR_OPT)" "$<" $(MLIR_LOWER_FLAGS) | "$(MLIR_TRANSLATE)" --mlir-to-llvmir -o "$(GEN_DIR)/$*.ll"'
	"$(OPT)" -O3 $(GEN_DIR)/$*.ll -o $(OBJ_DIR)/$*.bc
	"$(LLC)" -O3 -filetype=obj $(OBJ_DIR)/$*.bc -o $@

$(OBJ_DIR)/%.o: engine/vcgen/%.mlir | $(OBJ_DIR) $(GEN_DIR)
	bash -o pipefail -c '"$(MLIR_OPT)" "$<" $(MLIR_LOWER_FLAGS) | "$(MLIR_TRANSLATE)" --mlir-to-llvmir -o "$(GEN_DIR)/$*.ll"'
	"$(OPT)" -O3 $(GEN_DIR)/$*.ll -o $(OBJ_DIR)/$*.bc
	"$(LLC)" -O3 -filetype=obj $(OBJ_DIR)/$*.bc -o $@

$(OBJ_DIR)/%.o: tests/%.ll | $(OBJ_DIR)
	"$(OPT)" -O3 $< -o $(OBJ_DIR)/$*.bc
	"$(LLC)" -O3 -filetype=obj $(OBJ_DIR)/$*.bc -o $@

$(BIN_DIR)/ironflare-core: $(CORE_OBJS) $(OBJ_DIR)/ironflare_main.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

$(BIN_DIR)/test_arena: $(OBJ_DIR)/arena.o $(OBJ_DIR)/test_arena.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

$(BIN_DIR)/test_sha256: $(OBJ_DIR)/sha256.o $(OBJ_DIR)/test_sha256.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

$(BIN_DIR)/test_checker: $(OBJ_DIR)/arena.o $(OBJ_DIR)/sha256.o $(OBJ_DIR)/checker.o $(OBJ_DIR)/test_checker.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

$(BIN_DIR)/test_semantics: $(OBJ_DIR)/mir_v1.o $(OBJ_DIR)/mir_v2.o $(OBJ_DIR)/test_semantics.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

$(BIN_DIR)/test_pipeline: $(CORE_OBJS) $(OBJ_DIR)/test_pipeline.o | $(BIN_DIR)
	"$(CLANG)" -O3 $^ -o $@

test: $(BIN_DIR)/ironflare-core $(BIN_DIR)/ironflare-replay $(BIN_DIR)/ifmr-pack $(BIN_DIR)/ironflare-receipt $(BIN_DIR)/test_arena $(BIN_DIR)/test_sha256 $(BIN_DIR)/test_checker $(BIN_DIR)/test_semantics $(BIN_DIR)/test_pipeline $(BIN_DIR)/test_simd_vcgen $(BIN_DIR)/test_tnum_loop
	@echo "[test] Running Ring-0 arena unit & stress test..."
	@$(BIN_DIR)/test_arena
	@echo "[test] PASS: test_arena"
	@echo "[test] Running Ring-0 SHA-256 NIST CAVP vector test..."
	@$(BIN_DIR)/test_sha256
	@echo "[test] PASS: test_sha256"
	@echo "[test] Running Ring-0 O(P) proof checker soundness & 10k-step test..."
	@$(BIN_DIR)/test_checker
	@echo "[test] PASS: test_checker"
	@echo "[test] Running Ring-0 MLIR Profile v1 & v2 semantics test..."
	@$(BIN_DIR)/test_semantics
	@echo "[test] PASS: test_semantics"
	@echo "[test] Running MLIR SIMD <4 x i64> batch interval VCGen & 1M-op test..."
	@$(BIN_DIR)/test_simd_vcgen
	@echo "[test] PASS: test_simd_vcgen"
	@echo "[test] Running MLIR tnum reduced-product, loop widening & Ring-0 rules 17-18 test..."
	@$(BIN_DIR)/test_tnum_loop
	@echo "[test] PASS: test_tnum_loop"
	@echo "[test] Running End-to-End Pipeline & 10k-op MIR verification test..."
	@$(BIN_DIR)/test_pipeline
	@echo "[test] PASS: test_pipeline"
	@echo "[test] Running Drop-In cargo-anneal CLI parity & rustc MIR test suite..."
	@bash tests/test_cli_parity.sh
	@echo "[test] Running Differential test suite vs rustc -O0/-O2..."
	@bash tests/diff_rustc.sh

bench: $(BIN_DIR)/ironflare-core $(BIN_DIR)/ifmr-pack $(BIN_DIR)/test_arena $(BIN_DIR)/test_checker $(BIN_DIR)/test_pipeline
	@echo "[bench] Asymptotic scaling & Peak RSS benchmark (N = 100 .. 50,000 MIR ops):"
	@bash benchmarks/bench_scaling.sh
	@echo "[bench] Ring-0 arena (65,536 inserts + 65,536 lookups + overflow):"
	@/usr/bin/time -l $(BIN_DIR)/test_arena
	@echo "[bench] Ring-0 checker (8 soundness checks + 10,000-step O(P) proof + SHA-256 receipt):"
	@/usr/bin/time -l $(BIN_DIR)/test_checker
	@echo "[bench] End-to-End Pipeline (7 MIR proofs/refutations + 10,000-op MIR chain + Ring-0 certification):"
	@/usr/bin/time -l $(BIN_DIR)/test_pipeline

clean:
	rm -rf $(BUILD_DIR)
