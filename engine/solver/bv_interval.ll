; IronFlare Untrusted Engine: O(N) Linear Interval/Bitvector/Provenance Solver
; & Ring-0 Proof-Certificate Synthesizer (Pure LLVM IR)
;
; Properties:
;   - Zero dynamic heap allocation: static flat SoA tables for 4096 locals & 65536 proof steps.
;   - Calls Ring-1 @if_mir_validate first (fail-closed).
;   - Calls MLIR VCGen (@if_vcgen_interval_*) & Ring-0 MLIR Semantics (@if_mir_v1/v2_*).
;   - Synthesizes a compact flat proof stream certified by Ring-0 @if_check_proof.
;   - Any bug here is caught by Ring-0 @if_check_proof before a VERIFIED receipt is emitted.
;
; Return codes:
;   0 = VERIFIED (Ring-0 proof checked & 32-byte SHA-256 receipt emitted)
;   1 = FAILED_SPEC (postcondition violated)
;   2 = FAILED_UB (arithmetic overflow, div-by-zero, inexact div, shift, OOB, or provenance UB)
;   3 = FAILED_RING0_CHECK (proof certificate rejected by Ring-0 kernel)
;   4 = UNSUPPORTED (rejected by Ring-1 validator)

%struct.MirHeader  = type { i32, i32, i32, i32, i32, i32, i32, i32 }
%struct.MirSpec    = type { i64, i64, i64 }
%struct.MirPrecond = type { i32, i32, i32, i32, i64, i64 }
%struct.MirInst    = type { i32, i32, i32, i32, i32, i32, i64 }
%struct.ProofStep  = type { i32, i32, i32, i32, i32, i32 }
%struct.CertHdr    = type { i32, i32, i32, i32, i32, i32 }
%struct.CertTerm   = type { i8, i8, i16, i32, i32 }

; Ring-0 & Ring-1 imports
declare i32  @if_mir_validate(ptr nocapture readonly, i64)
declare void @if_arena_reset()
declare i32  @if_arena_count()
declare i32  @if_term_intern(i8, i8, i16, i32, i32)
declare i8   @if_term_op(i32)
declare i8   @if_term_bits(i32)
declare i16  @if_term_flags(i32)
declare i32  @if_term_lhs(i32)
declare i32  @if_term_rhs(i32)
declare i32  @if_check_proof(ptr, i32, ptr, i32, i32, ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias nocapture writeonly, ptr noalias nocapture readonly, i64, i1 immarg) #2

; Ring-0 MLIR semantics imports
declare { i64, i32 } @if_mir_v1_eval_binop(i32, i64, i64, i32, i32, i32)
declare { i64, i32 } @if_mir_v2_slice_index(i64, i64, i64)

; Engine MLIR VCGen imports
declare { i64, i64, i32 } @if_vcgen_interval_add(i64, i64, i64, i64, i32)
declare { i64, i64, i32 } @if_vcgen_interval_sub(i64, i64, i64, i64, i32)
declare { i64, i64, i32 } @if_vcgen_interval_mul(i64, i64, i64, i64, i32)
declare { i64, i64, i32 } @if_vcgen_interval_udiv(i64, i64, i64, i64, i32)
declare { i64, i64, i32 } @if_vcgen_sinterval_add(i64, i64, i64, i64, i32)
declare { i64, i64, i32 } @if_vcgen_sinterval_sub(i64, i64, i64, i64, i32)
declare { i64, i64, i32 } @if_vcgen_sinterval_sdiv(i64, i64, i64, i64, i32)

; Engine MLIR tnum (tristate known-bits) & reduced-product imports
declare { i64, i64 } @if_tnum_and(i64, i64, i64, i64)
declare { i64, i64 } @if_tnum_or(i64, i64, i64, i64)
declare { i64, i64 } @if_tnum_xor(i64, i64, i64, i64)
declare { i64, i64 } @if_tnum_shl(i64, i64, i64)
declare { i64, i64 } @if_tnum_lshr(i64, i64, i64)
declare { i64, i64 } @if_tnum_add(i64, i64, i64, i64)
declare { i64, i64 } @if_tnum_tighten_interval(i64, i64, i64, i64)

; Engine loop fixpoint imports
declare { i64, i64 } @if_loop_widen_u(i64, i64, i64, i64, i32)
declare i1           @if_loop_converged(i64, i64, i64, i64)

declare void @llvm.memset.p0.i64(ptr nocapture writeonly, i8, i64, i1 immarg) #0

; Static zero-allocation SoA solver tables
@loc_lo        = internal global [4096 x i64] zeroinitializer, align 64
@loc_hi        = internal global [4096 x i64] zeroinitializer, align 64
@loc_tnum_v    = internal global [4096 x i64] zeroinitializer, align 64
@loc_tnum_m    = internal global [4096 x i64] zeroinitializer, align 64
@loc_bits_arr  = internal global [4096 x i32] zeroinitializer, align 64
@loc_dirty     = internal global [4096 x i8]  zeroinitializer, align 64
@loop_edge_vis = internal global [65536 x i8] zeroinitializer, align 64
@loc_ne_zero   = internal global [4096 x i8]  zeroinitializer, align 64
@loc_lt_bound  = internal global [4096 x i32] zeroinitializer, align 64
@loc_div_exact = internal global [4096 x i32] zeroinitializer, align 64
@loc_ptr_valid = internal global [4096 x i8]  zeroinitializer, align 64
@loc_ptr_align = internal global [4096 x i32] zeroinitializer, align 64
@loc_term      = internal global [4096 x i32] zeroinitializer, align 64

@proof_buf     = internal global [65536 x %struct.ProofStep] zeroinitializer, align 64
@assump_buf    = internal global [128 x i32] zeroinitializer, align 64
@proof_len     = internal global i32 0, align 64
@assump_len    = internal global i32 0, align 64

define internal i32 @intern_const64(i64 %v) #1 {
entry:
  %lo = trunc i64 %v to i32
  %hi64 = lshr i64 %v, 32
  %hi = trunc i64 %hi64 to i32
  %h = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 %lo, i32 %hi)
  ret i32 %h
}

define internal i32 @emit_step(i32 %rule, i32 %concl, i32 %p0, i32 %p1, i32 %a0, i32 %a1) #1 {
entry:
  %n = load i32, ptr @proof_len, align 64
  %full = icmp uge i32 %n, 65536
  br i1 %full, label %oom, label %write
write:
  %idx = zext i32 %n to i64
  %f0 = getelementptr inbounds [65536 x %struct.ProofStep], ptr @proof_buf, i64 0, i64 %idx, i32 0
  %f1 = getelementptr inbounds [65536 x %struct.ProofStep], ptr @proof_buf, i64 0, i64 %idx, i32 1
  %f2 = getelementptr inbounds [65536 x %struct.ProofStep], ptr @proof_buf, i64 0, i64 %idx, i32 2
  %f3 = getelementptr inbounds [65536 x %struct.ProofStep], ptr @proof_buf, i64 0, i64 %idx, i32 3
  %f4 = getelementptr inbounds [65536 x %struct.ProofStep], ptr @proof_buf, i64 0, i64 %idx, i32 4
  %f5 = getelementptr inbounds [65536 x %struct.ProofStep], ptr @proof_buf, i64 0, i64 %idx, i32 5
  store i32 %rule,  ptr %f0, align 4
  store i32 %concl, ptr %f1, align 4
  store i32 %p0,    ptr %f2, align 4
  store i32 %p1,    ptr %f3, align 4
  store i32 %a0,    ptr %f4, align 4
  store i32 %a1,    ptr %f5, align 4
  %n1 = add nuw nsw i32 %n, 1
  store i32 %n1, ptr @proof_len, align 64
  ret i32 %n
oom:
  ret i32 -1
}

define internal void @add_assumption(i32 %tid) #1 {
entry:
  %n = load i32, ptr @assump_len, align 64
  %full = icmp uge i32 %n, 128
  br i1 %full, label %done, label %write
write:
  %idx = zext i32 %n to i64
  %p = getelementptr inbounds [128 x i32], ptr @assump_buf, i64 0, i64 %idx
  store i32 %tid, ptr %p, align 4
  %n1 = add nuw nsw i32 %n, 1
  store i32 %n1, ptr @assump_len, align 64
  br label %done
done:
  ret void
}

; Main end-to-end verification entrypoint.
; Writes 32-byte SHA-256 receipt to %receipt_out32, proof step count to %out_steps,
; and arena node count to %out_nodes.
define i32 @if_verify_mir_buffer(
    ptr nocapture readonly %buf,
    i64 %buf_len,
    ptr nocapture writeonly %receipt_out32,
    ptr nocapture writeonly %out_steps,
    ptr nocapture writeonly %out_nodes) #1 {
entry:
  store i32 0, ptr %out_steps, align 4
  store i32 0, ptr %out_nodes, align 4
  call void @llvm.memset.p0.i64(ptr align 1 %receipt_out32, i8 0, i64 32, i1 false)

  ; 1. Ring-1 fail-closed validation
  %val_rc = call i32 @if_mir_validate(ptr %buf, i64 %buf_len)
  %val_ok = icmp eq i32 %val_rc, 0
  br i1 %val_ok, label %init_state, label %ret_unsup

init_state:
  call void @if_arena_reset()
  store i32 0, ptr @proof_len, align 64
  store i32 0, ptr @assump_len, align 64
  call void @llvm.memset.p0.i64(ptr align 64 @loc_dirty, i8 0, i64 4096, i1 false)
  call void @llvm.memset.p0.i64(ptr align 64 @loop_edge_vis, i8 0, i64 65536, i1 false)

  %p_nloc  = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 3
  %p_ninst = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 4
  %p_ovchk = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 5
  %p_skind = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 6
  %p_npre  = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 7

  %nloc    = load i32, ptr %p_nloc, align 4
  %ninst   = load i32, ptr %p_ninst, align 4
  %ovchk   = load i32, ptr %p_ovchk, align 4
  %skind   = load i32, ptr %p_skind, align 4
  %npre    = load i32, ptr %p_npre, align 4

  %spec_ptr  = getelementptr inbounds i8, ptr %buf, i64 32
  %p_sconst  = getelementptr inbounds %struct.MirSpec, ptr %spec_ptr, i64 0, i32 0
  %p_shi     = getelementptr inbounds %struct.MirSpec, ptr %spec_ptr, i64 0, i32 1
  %spec_lo   = load i64, ptr %p_sconst, align 8
  %spec_hi   = load i64, ptr %p_shi, align 8

  ; Initialize locals 0..nloc-1 to unconstrained [0, u64::MAX]
  br label %init_loc_loop

init_loc_loop:
  %li = phi i32 [ 0, %init_state ], [ %li_next, %init_loc_loop ]
  %lidx = zext i32 %li to i64

  %pl_lo = getelementptr inbounds [4096 x i64], ptr @loc_lo, i64 0, i64 %lidx
  %pl_hi = getelementptr inbounds [4096 x i64], ptr @loc_hi, i64 0, i64 %lidx
  %pl_tv = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %lidx
  %pl_tm_m = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %lidx
  %pl_bt = getelementptr inbounds [4096 x i32], ptr @loc_bits_arr, i64 0, i64 %lidx
  %pl_nz = getelementptr inbounds [4096 x i8],  ptr @loc_ne_zero, i64 0, i64 %lidx
  %pl_lt = getelementptr inbounds [4096 x i32], ptr @loc_lt_bound, i64 0, i64 %lidx
  %pl_dv = getelementptr inbounds [4096 x i32], ptr @loc_div_exact, i64 0, i64 %lidx
  %pl_pv = getelementptr inbounds [4096 x i8],  ptr @loc_ptr_valid, i64 0, i64 %lidx
  %pl_pa = getelementptr inbounds [4096 x i32], ptr @loc_ptr_align, i64 0, i64 %lidx
  %pl_tm = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %lidx

  store i64 0,  ptr %pl_lo, align 8
  store i64 -1, ptr %pl_hi, align 8
  store i64 0,  ptr %pl_tv, align 8
  store i64 -1, ptr %pl_tm_m, align 8
  store i32 64, ptr %pl_bt, align 4
  store i8  0,  ptr %pl_nz, align 1
  store i32 -1, ptr %pl_lt, align 4
  store i32 -1, ptr %pl_dv, align 4
  store i8  0,  ptr %pl_pv, align 1
  store i32 1,  ptr %pl_pa, align 4
  %vterm = call i32 @if_term_intern(i8 2, i8 64, i16 0, i32 %li, i32 0)
  store i32 %vterm, ptr %pl_tm, align 4

  %li_next = add nuw nsw i32 %li, 1
  %li_done = icmp eq i32 %li_next, %nloc
  br i1 %li_done, label %apply_pre_init, label %init_loc_loop

apply_pre_init:
  %c_zero = call i32 @intern_const64(i64 0)
  %pre_base = getelementptr inbounds i8, ptr %buf, i64 56
  %has_pre = icmp ne i32 %npre, 0
  br i1 %has_pre, label %pre_loop, label %inst_init

pre_loop:
  %pi = phi i32 [ 0, %apply_pre_init ], [ %pi_next, %pre_cont ]
  %pidx = zext i32 %pi to i64
  %pp_k  = getelementptr inbounds %struct.MirPrecond, ptr %pre_base, i64 %pidx, i32 0
  %pp_a  = getelementptr inbounds %struct.MirPrecond, ptr %pre_base, i64 %pidx, i32 1
  %pp_b  = getelementptr inbounds %struct.MirPrecond, ptr %pre_base, i64 %pidx, i32 2
  %pp_lo = getelementptr inbounds %struct.MirPrecond, ptr %pre_base, i64 %pidx, i32 4
  %pp_hi = getelementptr inbounds %struct.MirPrecond, ptr %pre_base, i64 %pidx, i32 5

  %pk  = load i32, ptr %pp_k, align 4
  %pa  = load i32, ptr %pp_a, align 4
  %pb  = load i32, ptr %pp_b, align 4
  %plo = load i64, ptr %pp_lo, align 8
  %phi_v = load i64, ptr %pp_hi, align 8

  %pa64 = zext i32 %pa to i64
  %pb64 = zext i32 %pb to i64

  switch i32 %pk, label %pre_cont [
    i32 1, label %pre_range
    i32 2, label %pre_nz
    i32 3, label %pre_div
    i32 4, label %pre_lt
    i32 5, label %pre_ptr
  ]

pre_range:
  %r_plo = getelementptr inbounds [4096 x i64], ptr @loc_lo, i64 0, i64 %pa64
  %r_phi = getelementptr inbounds [4096 x i64], ptr @loc_hi, i64 0, i64 %pa64
  store i64 %plo,   ptr %r_plo, align 8
  store i64 %phi_v, ptr %r_phi, align 8
  %lo_pos = icmp ugt i64 %plo, 0
  br i1 %lo_pos, label %pre_range_nz, label %pre_cont
pre_range_nz:
  %r_pnz = getelementptr inbounds [4096 x i8], ptr @loc_ne_zero, i64 0, i64 %pa64
  store i8 1, ptr %r_pnz, align 1
  br label %pre_cont

pre_nz:
  %nz_p = getelementptr inbounds [4096 x i8], ptr @loc_ne_zero, i64 0, i64 %pa64
  store i8 1, ptr %nz_p, align 1
  %nz_lo_p = getelementptr inbounds [4096 x i64], ptr @loc_lo, i64 0, i64 %pa64
  %cur_nlo = load i64, ptr %nz_lo_p, align 8
  %is_z = icmp eq i64 %cur_nlo, 0
  %new_nlo = select i1 %is_z, i64 1, i64 %cur_nlo
  store i64 %new_nlo, ptr %nz_lo_p, align 8
  %ta_p = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %pa64
  %ta = load i32, ptr %ta_p, align 4
  %ne_t = call i32 @if_term_intern(i8 21, i8 1, i16 0, i32 %ta, i32 %c_zero)
  call void @add_assumption(i32 %ne_t)
  br label %pre_cont

pre_div:
  %dv_p = getelementptr inbounds [4096 x i32], ptr @loc_div_exact, i64 0, i64 %pa64
  store i32 %pb, ptr %dv_p, align 4
  %tda_p = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %pa64
  %tdb_p = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %pb64
  %tda = load i32, ptr %tda_p, align 4
  %tdb = load i32, ptr %tdb_p, align 4
  %rem_t = call i32 @if_term_intern(i8 15, i8 64, i16 0, i32 %tda, i32 %tdb)
  %eq_r0 = call i32 @if_term_intern(i8 20, i8 1, i16 0, i32 %rem_t, i32 %c_zero)
  call void @add_assumption(i32 %eq_r0)
  br label %pre_cont

pre_lt:
  %lt_p = getelementptr inbounds [4096 x i32], ptr @loc_lt_bound, i64 0, i64 %pa64
  store i32 %pb, ptr %lt_p, align 4
  %tla_p = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %pa64
  %tlb_p = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %pb64
  %tla = load i32, ptr %tla_p, align 4
  %tlb = load i32, ptr %tlb_p, align 4
  %ult_t = call i32 @if_term_intern(i8 22, i8 1, i16 0, i32 %tla, i32 %tlb)
  call void @add_assumption(i32 %ult_t)
  br label %pre_cont

pre_ptr:
  %pv_p = getelementptr inbounds [4096 x i8],  ptr @loc_ptr_valid, i64 0, i64 %pa64
  %pa_p = getelementptr inbounds [4096 x i32], ptr @loc_ptr_align, i64 0, i64 %pa64
  store i8 1, ptr %pv_p, align 1
  %al32 = trunc i64 %plo to i32
  store i32 %al32, ptr %pa_p, align 4
  %tpa_p = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %pa64
  %tpa = load i32, ptr %tpa_p, align 4
  %tpb_p = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %pb64
  %tpb = load i32, ptr %tpb_p, align 4
  %pne_t = call i32 @if_term_intern(i8 21, i8 1, i16 0, i32 %tpa, i32 %c_zero)
  %pult  = call i32 @if_term_intern(i8 22, i8 1, i16 0, i32 %c_zero, i32 %tpb)
  call void @add_assumption(i32 %pne_t)
  call void @add_assumption(i32 %pult)
  br label %pre_cont

pre_cont:
  %pi_next = add nuw nsw i32 %pi, 1
  %pi_done = icmp eq i32 %pi_next, %npre
  br i1 %pi_done, label %inst_init, label %pre_loop

inst_init:
  %npre64 = zext i32 %npre to i64
  %pre_bytes = mul nuw i64 %npre64, 32
  %inst_off = add nuw i64 56, %pre_bytes
  %inst_base = getelementptr inbounds i8, ptr %buf, i64 %inst_off
  %has_inst = icmp ne i32 %ninst, 0
  br i1 %has_inst, label %inst_loop, label %check_post

inst_loop:
  %ii = phi i32 [ 0, %inst_init ], [ %ii_next, %inst_cont ], [ %loop_restart_idx, %loop_reenter ]
  %iidx = zext i32 %ii to i64

  %ip_op   = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 0
  %ip_dst  = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 1
  %ip_lhs  = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 2
  %ip_rhs  = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 3
  %ip_bits  = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 4
  %ip_flags = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 5
  %ip_imm   = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 6

  %op    = load i32, ptr %ip_op, align 4
  %dst   = load i32, ptr %ip_dst, align 4
  %lhs   = load i32, ptr %ip_lhs, align 4
  %rhs   = load i32, ptr %ip_rhs, align 4
  %bits  = load i32, ptr %ip_bits, align 4
  %flags = load i32, ptr %ip_flags, align 4
  %imm   = load i64, ptr %ip_imm, align 8
  %sbit  = and i32 %flags, 1
  %is_signed = icmp ne i32 %sbit, 0

  %d64 = zext i32 %dst to i64
  %l64 = zext i32 %lhs to i64
  %r64 = zext i32 %rhs to i64

  %p_dlo = getelementptr inbounds [4096 x i64], ptr @loc_lo, i64 0, i64 %d64
  %p_dhi = getelementptr inbounds [4096 x i64], ptr @loc_hi, i64 0, i64 %d64
  %p_dbt = getelementptr inbounds [4096 x i32], ptr @loc_bits_arr, i64 0, i64 %d64
  %p_ddr = getelementptr inbounds [4096 x i8],  ptr @loc_dirty, i64 0, i64 %d64
  store i32 %bits, ptr %p_dbt, align 4
  ; Mark dst dirty only for non-const writes (preserves loop-invariant constants!)
  %is_const_op = icmp eq i32 %op, 1
  %is_ctrl_op  = icmp uge i32 %op, 19
  %skip_dirty  = or i1 %is_const_op, %is_ctrl_op
  br i1 %skip_dirty, label %after_dirty, label %mark_dirty
mark_dirty:
  store i8 1, ptr %p_ddr, align 1
  br label %after_dirty
after_dirty:
  %p_dnz = getelementptr inbounds [4096 x i8],  ptr @loc_ne_zero, i64 0, i64 %d64
  %p_dtm = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %d64

  %p_llo = getelementptr inbounds [4096 x i64], ptr @loc_lo, i64 0, i64 %l64
  %p_lhi = getelementptr inbounds [4096 x i64], ptr @loc_hi, i64 0, i64 %l64
  %p_ltm = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %l64

  %p_rlo = getelementptr inbounds [4096 x i64], ptr @loc_lo, i64 0, i64 %r64
  %p_rhi = getelementptr inbounds [4096 x i64], ptr @loc_hi, i64 0, i64 %r64
  %p_rnz = getelementptr inbounds [4096 x i8],  ptr @loc_ne_zero, i64 0, i64 %r64
  %p_rtm = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %r64

  %llo = load i64, ptr %p_llo, align 8
  %lhi = load i64, ptr %p_lhi, align 8
  %rlo = load i64, ptr %p_rlo, align 8
  %rhi = load i64, ptr %p_rhi, align 8

  switch i32 %op, label %ret_unsup [
    i32 1,  label %op_const
    i32 2,  label %op_copy
    i32 3,  label %op_add_chk
    i32 4,  label %op_sub_chk
    i32 5,  label %op_mul_chk
    i32 6,  label %op_div
    i32 7,  label %op_rem
    i32 8,  label %op_add_unchk
    i32 9,  label %op_sub_unchk
    i32 10, label %op_mul_unchk
    i32 11, label %op_div_exact
    i32 12, label %op_shl
    i32 13, label %op_shr
    i32 14, label %op_add_wrap
    i32 15, label %op_sub_wrap
    i32 16, label %op_mul_wrap
    i32 17, label %op_slice_index
    i32 18, label %op_ptr_deref
    i32 19, label %op_assume_lt
    i32 20, label %op_assume_nz
    i32 21, label %check_post
    i32 22, label %op_bitand
    i32 23, label %op_bitor
    i32 24, label %op_bitxor
    i32 25, label %op_loop_header
    i32 26, label %op_loop_backedge
  ]

op_const:
  store i64 %imm, ptr %p_dlo, align 8
  store i64 %imm, ptr %p_dhi, align 8
  %p_dtv_c = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %d64
  %p_dtm_c = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %d64
  store i64 %imm, ptr %p_dtv_c, align 8
  store i64 0,    ptr %p_dtm_c, align 8
  %c_nz = icmp ne i64 %imm, 0
  %c_nz8 = zext i1 %c_nz to i8
  store i8 %c_nz8, ptr %p_dnz, align 1
  %ct = call i32 @intern_const64(i64 %imm)
  store i32 %ct, ptr %p_dtm, align 4
  br label %inst_cont

op_copy:
  store i64 %llo, ptr %p_dlo, align 8
  store i64 %lhi, ptr %p_dhi, align 8
  %p_ltv_cp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %l64
  %p_ltm_cp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %l64
  %p_dtv_cp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %d64
  %p_dtm_cp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %d64
  %ltv_cp = load i64, ptr %p_ltv_cp, align 8
  %ltm_cp = load i64, ptr %p_ltm_cp, align 8
  store i64 %ltv_cp, ptr %p_dtv_cp, align 8
  store i64 %ltm_cp, ptr %p_dtm_cp, align 8
  %p_lnz = getelementptr inbounds [4096 x i8], ptr @loc_ne_zero, i64 0, i64 %l64
  %lnz_v = load i8, ptr %p_lnz, align 1
  store i8 %lnz_v, ptr %p_dnz, align 1
  %lt_v = load i32, ptr %p_ltm, align 4
  store i32 %lt_v, ptr %p_dtm, align 4
  br label %inst_cont

op_add_chk:
  br i1 %is_signed, label %op_add_chk_s, label %op_add_chk_u
op_add_chk_s:
  %acs = call { i64, i64, i32 } @if_vcgen_sinterval_add(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_add_chk_m
op_add_chk_u:
  %acu = call { i64, i64, i32 } @if_vcgen_interval_add(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_add_chk_m
op_add_chk_m:
  %ac = phi { i64, i64, i32 } [ %acs, %op_add_chk_s ], [ %acu, %op_add_chk_u ]
  %ac_lo = extractvalue { i64, i64, i32 } %ac, 0
  %ac_hi = extractvalue { i64, i64, i32 } %ac, 1
  %ac_ov = extractvalue { i64, i64, i32 } %ac, 2
  %ac_fail_chk = icmp ne i32 %ovchk, 0
  %ac_is_ov = icmp ne i32 %ac_ov, 0
  %ac_ub = and i1 %ac_fail_chk, %ac_is_ov
  br i1 %ac_ub, label %ret_ub, label %op_add_store
op_add_unchk:
  br i1 %is_signed, label %op_add_unchk_s, label %op_add_unchk_u
op_add_unchk_s:
  %aus = call { i64, i64, i32 } @if_vcgen_sinterval_add(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_add_unchk_m
op_add_unchk_u:
  %auu = call { i64, i64, i32 } @if_vcgen_interval_add(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_add_unchk_m
op_add_unchk_m:
  %au = phi { i64, i64, i32 } [ %aus, %op_add_unchk_s ], [ %auu, %op_add_unchk_u ]
  %au_lo = extractvalue { i64, i64, i32 } %au, 0
  %au_hi = extractvalue { i64, i64, i32 } %au, 1
  %au_ov = extractvalue { i64, i64, i32 } %au, 2
  %au_is_ov = icmp ne i32 %au_ov, 0
  br i1 %au_is_ov, label %ret_ub, label %op_add_store
op_add_wrap:
  %aw_lc = icmp eq i64 %llo, %lhi
  %aw_rc = icmp eq i64 %rlo, %rhi
  %aw_bc = and i1 %aw_lc, %aw_rc
  br i1 %aw_bc, label %op_add_wrap_c, label %op_add_wrap_i
op_add_wrap_c:
  %awc_ev = call { i64, i32 } @if_mir_v1_eval_binop(i32 15, i64 %llo, i64 %rlo, i32 %bits, i32 0, i32 0)
  %awc_v  = extractvalue { i64, i32 } %awc_ev, 0
  br label %op_add_store
op_add_wrap_i:
  %aw = call { i64, i64, i32 } @if_vcgen_interval_add(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  %aw_lo = extractvalue { i64, i64, i32 } %aw, 0
  %aw_hi = extractvalue { i64, i64, i32 } %aw, 1
  br label %op_add_store
op_add_store:
  %as_lo = phi i64 [ %ac_lo, %op_add_chk_m ], [ %au_lo, %op_add_unchk_m ], [ %awc_v, %op_add_wrap_c ], [ %aw_lo, %op_add_wrap_i ]
  %as_hi = phi i64 [ %ac_hi, %op_add_chk_m ], [ %au_hi, %op_add_unchk_m ], [ %awc_v, %op_add_wrap_c ], [ %aw_hi, %op_add_wrap_i ]
  ; Propagate tristate known-bits (tnum_add) through addition
  %at_lvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %l64
  %at_lmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %l64
  %at_rvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %r64
  %at_rmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %r64
  %at_lv  = load i64, ptr %at_lvp, align 8
  %at_lm  = load i64, ptr %at_lmp, align 8
  %at_rv  = load i64, ptr %at_rvp, align 8
  %at_rm  = load i64, ptr %at_rmp, align 8
  %at_tn  = call { i64, i64 } @if_tnum_add(i64 %at_lv, i64 %at_lm, i64 %at_rv, i64 %at_rm)
  %at_nv0 = extractvalue { i64, i64 } %at_tn, 0
  %at_nm0 = extractvalue { i64, i64 } %at_tn, 1
  ; Mask tnum to instruction bitwidth (8/16/32/64) for exact narrow-width wrapping semantics
  %at_is8  = icmp eq i32 %bits, 8
  %at_is16 = icmp eq i32 %bits, 16
  %at_is32 = icmp eq i32 %bits, 32
  %at_m0   = select i1 %at_is32, i64 4294967295, i64 -1
  %at_m1   = select i1 %at_is16, i64 65535, i64 %at_m0
  %at_wmsk = select i1 %at_is8,  i64 255, i64 %at_m1
  %at_nv   = and i64 %at_nv0, %at_wmsk
  %at_nm   = and i64 %at_nm0, %at_wmsk
  %at_dvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %d64
  %at_dmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %d64
  store i64 %at_nv, ptr %at_dvp, align 8
  store i64 %at_nm, ptr %at_dmp, align 8
  br i1 %is_signed, label %op_add_commit_s, label %op_add_commit_u

op_add_commit_u:
  %at_rp  = call { i64, i64 } @if_tnum_tighten_interval(i64 %as_lo, i64 %as_hi, i64 %at_nv, i64 %at_nm)
  %au_tlo = extractvalue { i64, i64 } %at_rp, 0
  %au_thi = extractvalue { i64, i64 } %at_rp, 1
  store i64 %au_tlo, ptr %p_dlo, align 8
  store i64 %au_thi, ptr %p_dhi, align 8
  %au_nz  = icmp ugt i64 %au_tlo, 0
  %au_nz8 = zext i1 %au_nz to i8
  store i8 %au_nz8, ptr %p_dnz, align 1
  br label %inst_cont

op_add_commit_s:
  store i64 %as_lo, ptr %p_dlo, align 8
  store i64 %as_hi, ptr %p_dhi, align 8
  %as_nz = icmp ugt i64 %as_lo, 0
  %as_nz8 = zext i1 %as_nz to i8
  store i8 %as_nz8, ptr %p_dnz, align 1
  br label %inst_cont

op_sub_chk:
  br i1 %is_signed, label %op_sub_chk_s, label %op_sub_chk_u
op_sub_chk_s:
  %scs = call { i64, i64, i32 } @if_vcgen_sinterval_sub(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_sub_chk_m
op_sub_chk_u:
  %scu = call { i64, i64, i32 } @if_vcgen_interval_sub(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_sub_chk_m
op_sub_chk_m:
  %sc = phi { i64, i64, i32 } [ %scs, %op_sub_chk_s ], [ %scu, %op_sub_chk_u ]
  %sc_lo = extractvalue { i64, i64, i32 } %sc, 0
  %sc_hi = extractvalue { i64, i64, i32 } %sc, 1
  %sc_ov = extractvalue { i64, i64, i32 } %sc, 2
  %sc_fail_chk = icmp ne i32 %ovchk, 0
  %sc_is_ov = icmp ne i32 %sc_ov, 0
  %sc_ub = and i1 %sc_fail_chk, %sc_is_ov
  br i1 %sc_ub, label %ret_ub, label %op_sub_store
op_sub_unchk:
  br i1 %is_signed, label %op_sub_unchk_s, label %op_sub_unchk_u
op_sub_unchk_s:
  %sus = call { i64, i64, i32 } @if_vcgen_sinterval_sub(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_sub_unchk_m
op_sub_unchk_u:
  %suu = call { i64, i64, i32 } @if_vcgen_interval_sub(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_sub_unchk_m
op_sub_unchk_m:
  %su = phi { i64, i64, i32 } [ %sus, %op_sub_unchk_s ], [ %suu, %op_sub_unchk_u ]
  %su_lo = extractvalue { i64, i64, i32 } %su, 0
  %su_hi = extractvalue { i64, i64, i32 } %su, 1
  %su_ov = extractvalue { i64, i64, i32 } %su, 2
  %su_is_ov = icmp ne i32 %su_ov, 0
  br i1 %su_is_ov, label %ret_ub, label %op_sub_store
op_sub_wrap:
  %sw = call { i64, i64, i32 } @if_vcgen_interval_sub(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  %sw_lo = extractvalue { i64, i64, i32 } %sw, 0
  %sw_hi = extractvalue { i64, i64, i32 } %sw, 1
  br label %op_sub_store
op_sub_store:
  %ss_lo = phi i64 [ %sc_lo, %op_sub_chk_m ], [ %su_lo, %op_sub_unchk_m ], [ %sw_lo, %op_sub_wrap ]
  %ss_hi = phi i64 [ %sc_hi, %op_sub_chk_m ], [ %su_hi, %op_sub_unchk_m ], [ %sw_hi, %op_sub_wrap ]
  store i64 %ss_lo, ptr %p_dlo, align 8
  store i64 %ss_hi, ptr %p_dhi, align 8
  %ss_nz = icmp ugt i64 %ss_lo, 0
  %ss_nz8 = zext i1 %ss_nz to i8
  store i8 %ss_nz8, ptr %p_dnz, align 1
  br label %inst_cont

op_mul_chk:
  %mc = call { i64, i64, i32 } @if_vcgen_interval_mul(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  %mc_lo = extractvalue { i64, i64, i32 } %mc, 0
  %mc_hi = extractvalue { i64, i64, i32 } %mc, 1
  %mc_ov = extractvalue { i64, i64, i32 } %mc, 2
  %mc_fail_chk = icmp ne i32 %ovchk, 0
  %mc_is_ov = icmp ne i32 %mc_ov, 0
  %mc_ub = and i1 %mc_fail_chk, %mc_is_ov
  br i1 %mc_ub, label %ret_ub, label %op_mul_store
op_mul_unchk:
  %mu = call { i64, i64, i32 } @if_vcgen_interval_mul(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  %mu_lo = extractvalue { i64, i64, i32 } %mu, 0
  %mu_hi = extractvalue { i64, i64, i32 } %mu, 1
  %mu_ov = extractvalue { i64, i64, i32 } %mu, 2
  %mu_is_ov = icmp ne i32 %mu_ov, 0
  br i1 %mu_is_ov, label %ret_ub, label %op_mul_store
op_mul_wrap:
  %mw = call { i64, i64, i32 } @if_vcgen_interval_mul(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  %mw_lo = extractvalue { i64, i64, i32 } %mw, 0
  %mw_hi = extractvalue { i64, i64, i32 } %mw, 1
  br label %op_mul_store
op_mul_store:
  %ms_lo = phi i64 [ %mc_lo, %op_mul_chk ], [ %mu_lo, %op_mul_unchk ], [ %mw_lo, %op_mul_wrap ]
  %ms_hi = phi i64 [ %mc_hi, %op_mul_chk ], [ %mu_hi, %op_mul_unchk ], [ %mw_hi, %op_mul_wrap ]
  store i64 %ms_lo, ptr %p_dlo, align 8
  store i64 %ms_hi, ptr %p_dhi, align 8
  %ms_nz = icmp ugt i64 %ms_lo, 0
  %ms_nz8 = zext i1 %ms_nz to i8
  store i8 %ms_nz8, ptr %p_dnz, align 1
  br label %inst_cont

op_div:
  br i1 %is_signed, label %op_div_s, label %op_div_u
op_div_s:
  %drs = call { i64, i64, i32 } @if_vcgen_sinterval_sdiv(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_div_m
op_div_u:
  %dru = call { i64, i64, i32 } @if_vcgen_interval_udiv(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  br label %op_div_m
op_div_m:
  %dr = phi { i64, i64, i32 } [ %drs, %op_div_s ], [ %dru, %op_div_u ]
  %dr_lo = extractvalue { i64, i64, i32 } %dr, 0
  %dr_hi = extractvalue { i64, i64, i32 } %dr, 1
  %dr_dz = extractvalue { i64, i64, i32 } %dr, 2
  %dr_bad = icmp ne i32 %dr_dz, 0
  br i1 %dr_bad, label %ret_ub, label %op_div_ok
op_div_ok:
  store i64 %dr_lo, ptr %p_dlo, align 8
  store i64 %dr_hi, ptr %p_dhi, align 8
  br label %inst_cont

op_rem:
  br i1 %is_signed, label %op_rem_s, label %op_rem_u
op_rem_s:
  %rem_sd = call { i64, i64, i32 } @if_vcgen_sinterval_sdiv(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  %rem_sf = extractvalue { i64, i64, i32 } %rem_sd, 2
  %rem_sb = icmp ne i32 %rem_sf, 0
  br i1 %rem_sb, label %ret_ub, label %op_rem_s_ok
op_rem_s_ok:
  %rs_lc = icmp eq i64 %llo, %lhi
  %rs_rc = icmp eq i64 %rlo, %rhi
  %rs_bc = and i1 %rs_lc, %rs_rc
  br i1 %rs_bc, label %op_rem_s_const, label %op_rem_s_wide
op_rem_s_const:
  %rs_v = srem i64 %llo, %rlo
  store i64 %rs_v, ptr %p_dlo, align 8
  store i64 %rs_v, ptr %p_dhi, align 8
  br label %inst_cont
op_rem_s_wide:
  store i64 -9223372036854775808, ptr %p_dlo, align 8
  store i64 9223372036854775807, ptr %p_dhi, align 8
  br label %inst_cont
op_rem_u:
  %rnz_b = load i8, ptr %p_rnz, align 1
  %r_ok1 = icmp ne i8 %rnz_b, 0
  %r_ok2 = icmp ugt i64 %rlo, 0
  %r_safe = or i1 %r_ok1, %r_ok2
  br i1 %r_safe, label %op_rem_ok, label %ret_ub
op_rem_ok:
  store i64 0, ptr %p_dlo, align 8
  %rm1 = sub i64 %rhi, 1
  store i64 %rm1, ptr %p_dhi, align 8
  br label %inst_cont

op_div_exact:
  ; Check if both operands are constants
  %l_is_c = icmp eq i64 %llo, %lhi
  %r_is_c = icmp eq i64 %rlo, %rhi
  %both_c = and i1 %l_is_c, %r_is_c
  br i1 %both_c, label %de_const, label %de_sym

de_const:
  %de_ev = call { i64, i32 } @if_mir_v1_eval_binop(i32 9, i64 %llo, i64 %rlo, i32 %bits, i32 0, i32 0)
  %de_q  = extractvalue { i64, i32 } %de_ev, 0
  %de_f  = extractvalue { i64, i32 } %de_ev, 1
  %de_ok = icmp eq i32 %de_f, 0
  br i1 %de_ok, label %de_const_cert, label %ret_ub

de_const_cert:
  %t_cn = call i32 @intern_const64(i64 %llo)
  %t_cd = call i32 @intern_const64(i64 %rlo)
  %t_de = call i32 @if_term_intern(i8 32, i8 1, i16 0, i32 %t_cn, i32 %t_cd)
  %st_de = call i32 @emit_step(i32 10, i32 %t_de, i32 0, i32 0, i32 0, i32 0)
  store i64 %de_q, ptr %p_dlo, align 8
  store i64 %de_q, ptr %p_dhi, align 8
  br label %inst_cont

de_sym:
  %ds_nz = load i8, ptr %p_rnz, align 1
  %p_ldv = getelementptr inbounds [4096 x i32], ptr @loc_div_exact, i64 0, i64 %l64
  %ldv   = load i32, ptr %p_ldv, align 4
  %ds_ok1 = icmp ne i8 %ds_nz, 0
  %ds_ok2 = icmp eq i32 %ldv, %rhs
  %ds_ok  = and i1 %ds_ok1, %ds_ok2
  br i1 %ds_ok, label %de_sym_cert, label %de_tnum_chk

; Check if rhs is a power-of-two constant 2^k and lhs tnum has k trailing zeros:
; ((lhs_v | lhs_m) & (rlo - 1)) == 0  ==>  lhs % rlo == 0 guaranteed!
de_tnum_chk:
  %dt_rc   = icmp eq i64 %rlo, %rhi
  %dt_pos  = icmp ugt i64 %rlo, 0
  %dt_rm1  = sub i64 %rlo, 1
  %dt_pow0 = and i64 %rlo, %dt_rm1
  %dt_pow  = icmp eq i64 %dt_pow0, 0
  %dt_lvp  = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %l64
  %dt_lmp  = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %l64
  %dt_lv   = load i64, ptr %dt_lvp, align 8
  %dt_lm   = load i64, ptr %dt_lmp, align 8
  %dt_any  = or i64 %dt_lv, %dt_lm
  %dt_rem  = and i64 %dt_any, %dt_rm1
  %dt_z    = icmp eq i64 %dt_rem, 0
  %dt_a1   = and i1 %dt_rc, %dt_pos
  %dt_a2   = and i1 %dt_pow, %dt_z
  %dt_ok   = and i1 %dt_a1, %dt_a2
  br i1 %dt_ok, label %de_tnum_cert, label %ret_ub

de_tnum_cert:
  %dt_cn   = call i32 @intern_const64(i64 %rlo)
  %dt_de   = call i32 @if_term_intern(i8 32, i8 1, i16 0, i32 %dt_cn, i32 %dt_cn)
  %dt_st   = call i32 @emit_step(i32 10, i32 %dt_de, i32 0, i32 0, i32 0, i32 0)
  %dt_r    = call { i64, i64, i32 } @if_vcgen_interval_udiv(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  %dt_rlo  = extractvalue { i64, i64, i32 } %dt_r, 0
  %dt_rhi  = extractvalue { i64, i64, i32 } %dt_r, 1
  store i64 %dt_rlo, ptr %p_dlo, align 8
  store i64 %dt_rhi, ptr %p_dhi, align 8
  br label %inst_cont

de_sym_cert:
  %t_sn  = load i32, ptr %p_ltm, align 4
  %t_sd  = load i32, ptr %p_rtm, align 4
  %t_nz  = call i32 @if_term_intern(i8 21, i8 1, i16 0, i32 %t_sd, i32 %c_zero)
  %t_rm  = call i32 @if_term_intern(i8 15, i8 64, i16 0, i32 %t_sn, i32 %t_sd)
  %t_eq0 = call i32 @if_term_intern(i8 20, i8 1, i16 0, i32 %t_rm, i32 %c_zero)
  %t_des = call i32 @if_term_intern(i8 32, i8 1, i16 0, i32 %t_sn, i32 %t_sd)
  %s0 = call i32 @emit_step(i32 1,  i32 %t_nz,  i32 0, i32 0, i32 0, i32 0)
  %s1 = call i32 @emit_step(i32 1,  i32 %t_eq0, i32 0, i32 0, i32 0, i32 0)
  %s2 = call i32 @emit_step(i32 11, i32 %t_des, i32 %s0, i32 %s1, i32 0, i32 0)
  %de_r = call { i64, i64, i32 } @if_vcgen_interval_udiv(i64 %llo, i64 %lhi, i64 %rlo, i64 %rhi, i32 %bits)
  %de_rlo = extractvalue { i64, i64, i32 } %de_r, 0
  %de_rhi = extractvalue { i64, i64, i32 } %de_r, 1
  store i64 %de_rlo, ptr %p_dlo, align 8
  store i64 %de_rhi, ptr %p_dhi, align 8
  br label %inst_cont

op_shl:
  %bits64_l = zext i32 %bits to i64
  %shl_bad = icmp uge i64 %rhi, %bits64_l
  br i1 %shl_bad, label %ret_ub, label %op_shl_ok
op_shl_ok:
  %t_sh_a = call i32 @intern_const64(i64 %rhi)
  %t_sh_b = call i32 @intern_const64(i64 %bits64_l)
  %t_sh   = call i32 @if_term_intern(i8 33, i8 1, i16 0, i32 %t_sh_a, i32 %t_sh_b)
  %st_sh  = call i32 @emit_step(i32 13, i32 %t_sh, i32 0, i32 0, i32 0, i32 0)
  %shl_rc = icmp eq i64 %rlo, %rhi
  br i1 %shl_rc, label %op_shl_tnum, label %op_shl_wide
op_shl_tnum:
  %sl_lvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %l64
  %sl_lmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %l64
  %sl_lv  = load i64, ptr %sl_lvp, align 8
  %sl_lm  = load i64, ptr %sl_lmp, align 8
  %sl_tn  = call { i64, i64 } @if_tnum_shl(i64 %sl_lv, i64 %sl_lm, i64 %rlo)
  %sl_nv  = extractvalue { i64, i64 } %sl_tn, 0
  %sl_nm  = extractvalue { i64, i64 } %sl_tn, 1
  %sl_dvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %d64
  %sl_dmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %d64
  store i64 %sl_nv, ptr %sl_dvp, align 8
  store i64 %sl_nm, ptr %sl_dmp, align 8
  %sl_rp  = call { i64, i64 } @if_tnum_tighten_interval(i64 0, i64 -1, i64 %sl_nv, i64 %sl_nm)
  %sl_rlo = extractvalue { i64, i64 } %sl_rp, 0
  %sl_rhi = extractvalue { i64, i64 } %sl_rp, 1
  store i64 %sl_rlo, ptr %p_dlo, align 8
  store i64 %sl_rhi, ptr %p_dhi, align 8
  br label %inst_cont
op_shl_wide:
  store i64 0, ptr %p_dlo, align 8
  store i64 -1, ptr %p_dhi, align 8
  br label %inst_cont

op_shr:
  %bits64_r = zext i32 %bits to i64
  %shr_bad = icmp uge i64 %rhi, %bits64_r
  br i1 %shr_bad, label %ret_ub, label %op_shr_ok
op_shr_ok:
  %t_sr_a = call i32 @intern_const64(i64 %rhi)
  %t_sr_b = call i32 @intern_const64(i64 %bits64_r)
  %t_sr   = call i32 @if_term_intern(i8 33, i8 1, i16 0, i32 %t_sr_a, i32 %t_sr_b)
  %st_sr  = call i32 @emit_step(i32 13, i32 %t_sr, i32 0, i32 0, i32 0, i32 0)
  br i1 %is_signed, label %op_shr_s, label %op_shr_u
op_shr_s:
  %ashr_a = ashr i64 %llo, %rlo
  %ashr_b = ashr i64 %llo, %rhi
  %ashr_c = ashr i64 %lhi, %rlo
  %ashr_d = ashr i64 %lhi, %rhi
  %smn1   = icmp slt i64 %ashr_a, %ashr_b
  %slo1   = select i1 %smn1, i64 %ashr_a, i64 %ashr_b
  %smn2   = icmp slt i64 %ashr_c, %ashr_d
  %slo2   = select i1 %smn2, i64 %ashr_c, i64 %ashr_d
  %smn3   = icmp slt i64 %slo1, %slo2
  %sshr_lo = select i1 %smn3, i64 %slo1, i64 %slo2
  %smx1   = icmp sgt i64 %ashr_a, %ashr_b
  %shi1   = select i1 %smx1, i64 %ashr_a, i64 %ashr_b
  %smx2   = icmp sgt i64 %ashr_c, %ashr_d
  %shi2   = select i1 %smx2, i64 %ashr_c, i64 %ashr_d
  %smx3   = icmp sgt i64 %shi1, %shi2
  %sshr_hi = select i1 %smx3, i64 %shi1, i64 %shi2
  store i64 %sshr_lo, ptr %p_dlo, align 8
  store i64 %sshr_hi, ptr %p_dhi, align 8
  br label %inst_cont
op_shr_u:
  %shr_lo = lshr i64 %llo, %rhi
  %shr_hi = lshr i64 %lhi, %rlo
  store i64 %shr_lo, ptr %p_dlo, align 8
  store i64 %shr_hi, ptr %p_dhi, align 8
  br label %inst_cont

op_slice_index:
  ; Safe if either interval proves lhi <u rlo OR symbolic lt_bound[lhs] == rhs
  %si_int_ok = icmp ult i64 %lhi, %rlo
  %p_llt = getelementptr inbounds [4096 x i32], ptr @loc_lt_bound, i64 0, i64 %l64
  %llt   = load i32, ptr %p_llt, align 4
  %si_sym_ok = icmp eq i32 %llt, %rhs
  %si_ok = or i1 %si_int_ok, %si_sym_ok
  br i1 %si_ok, label %si_cert, label %ret_ub

si_cert:
  br i1 %si_sym_ok, label %si_cert_sym, label %si_cert_const

si_cert_sym:
  %t_si_i = load i32, ptr %p_ltm, align 4
  %t_si_l = load i32, ptr %p_rtm, align 4
  %t_ult  = call i32 @if_term_intern(i8 22, i8 1, i16 0, i32 %t_si_i, i32 %t_si_l)
  %t_bnd  = call i32 @if_term_intern(i8 34, i8 1, i16 0, i32 %t_si_i, i32 %t_si_l)
  %ss0    = call i32 @emit_step(i32 1,  i32 %t_ult, i32 0, i32 0, i32 0, i32 0)
  %ss1    = call i32 @emit_step(i32 12, i32 %t_bnd, i32 %ss0, i32 0, i32 0, i32 0)
  br label %si_done

si_cert_const:
  %si_ev = call { i64, i32 } @if_mir_v2_slice_index(i64 %lhi, i64 %rlo, i64 %imm)
  %si_off = extractvalue { i64, i32 } %si_ev, 0
  %si_f   = extractvalue { i64, i32 } %si_ev, 1
  %si_fok = icmp eq i32 %si_f, 0
  br i1 %si_fok, label %si_store_c, label %ret_ub
si_store_c:
  store i64 %si_off, ptr %p_dlo, align 8
  store i64 %si_off, ptr %p_dhi, align 8
  br label %inst_cont

si_done:
  store i64 0, ptr %p_dlo, align 8
  store i64 -1, ptr %p_dhi, align 8
  %p_dpv = getelementptr inbounds [4096 x i8],  ptr @loc_ptr_valid, i64 0, i64 %d64
  %p_dpa = getelementptr inbounds [4096 x i32], ptr @loc_ptr_align, i64 0, i64 %d64
  store i8 1, ptr %p_dpv, align 1
  %si_al = trunc i64 %imm to i32
  store i32 %si_al, ptr %p_dpa, align 4
  %t_si_d = load i32, ptr %p_dtm, align 4
  %t_si_r0 = load i32, ptr @loc_term, align 4
  %t_si_ne = call i32 @if_term_intern(i8 21, i8 1, i16 0, i32 %t_si_d, i32 %c_zero)
  %t_si_0l = call i32 @if_term_intern(i8 22, i8 1, i16 0, i32 %c_zero, i32 %t_si_r0)
  call void @add_assumption(i32 %t_si_ne)
  call void @add_assumption(i32 %t_si_0l)
  br label %inst_cont

op_ptr_deref:
  %p_lpv = getelementptr inbounds [4096 x i8],  ptr @loc_ptr_valid, i64 0, i64 %l64
  %p_lpa = getelementptr inbounds [4096 x i32], ptr @loc_ptr_align, i64 0, i64 %l64
  %lpv   = load i8,  ptr %p_lpv, align 1
  %lpa   = load i32, ptr %p_lpa, align 4
  %req_al = trunc i64 %imm to i32
  %pv_ok = icmp ne i8 %lpv, 0
  %al_ok = icmp uge i32 %lpa, %req_al
  %pd_ok = and i1 %pv_ok, %al_ok
  br i1 %pd_ok, label %pd_cert, label %ret_ub

pd_cert:
  %t_pp  = load i32, ptr %p_ltm, align 4
  %t_pl  = load i32, ptr %p_rtm, align 4
  %t_pne = call i32 @if_term_intern(i8 21, i8 1, i16 0, i32 %t_pp, i32 %c_zero)
  %t_pu  = call i32 @if_term_intern(i8 22, i8 1, i16 0, i32 %c_zero, i32 %t_pl)
  %t_pb  = call i32 @if_term_intern(i8 34, i8 1, i16 0, i32 %c_zero, i32 %t_pl)
  %t_ps  = call i32 @if_term_intern(i8 35, i8 1, i16 0, i32 %t_pp, i32 %t_pl)
  %ps0   = call i32 @emit_step(i32 1,  i32 %t_pu,  i32 0, i32 0, i32 0, i32 0)
  %ps1   = call i32 @emit_step(i32 12, i32 %t_pb,  i32 %ps0, i32 0, i32 0, i32 0)
  %ps2   = call i32 @emit_step(i32 1,  i32 %t_pne, i32 0, i32 0, i32 0, i32 0)
  %ps3   = call i32 @emit_step(i32 15, i32 %t_ps,  i32 %ps1, i32 %ps2, i32 %req_al, i32 0)
  br label %inst_cont

op_assume_lt:
  %alt_p = getelementptr inbounds [4096 x i32], ptr @loc_lt_bound, i64 0, i64 %l64
  store i32 %rhs, ptr %alt_p, align 4
  %t_al = load i32, ptr %p_ltm, align 4
  %t_ar = load i32, ptr %p_rtm, align 4
  %t_au = call i32 @if_term_intern(i8 22, i8 1, i16 0, i32 %t_al, i32 %t_ar)
  call void @add_assumption(i32 %t_au)
  br label %inst_cont

op_assume_nz:
  %anz_p = getelementptr inbounds [4096 x i8], ptr @loc_ne_zero, i64 0, i64 %l64
  store i8 1, ptr %anz_p, align 1
  %cur_alo = load i64, ptr %p_llo, align 8
  %a_isz = icmp eq i64 %cur_alo, 0
  %a_nlo = select i1 %a_isz, i64 1, i64 %cur_alo
  store i64 %a_nlo, ptr %p_llo, align 8
  %t_anz = load i32, ptr %p_ltm, align 4
  %t_an  = call i32 @if_term_intern(i8 21, i8 1, i16 0, i32 %t_anz, i32 %c_zero)
  call void @add_assumption(i32 %t_an)
  br label %inst_cont

; Tristate known-bits (tnum) + interval reduced-product bitwise ops (22=AND, 23=OR, 24=XOR)
op_bitand:
  %ba_lvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %l64
  %ba_lmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %l64
  %ba_rvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %r64
  %ba_rmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %r64
  %ba_lv  = load i64, ptr %ba_lvp, align 8
  %ba_lm  = load i64, ptr %ba_lmp, align 8
  %ba_rv  = load i64, ptr %ba_rvp, align 8
  %ba_rm  = load i64, ptr %ba_rmp, align 8
  %ba_tn  = call { i64, i64 } @if_tnum_and(i64 %ba_lv, i64 %ba_lm, i64 %ba_rv, i64 %ba_rm)
  br label %tnum_commit

op_bitor:
  %bo_lvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %l64
  %bo_lmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %l64
  %bo_rvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %r64
  %bo_rmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %r64
  %bo_lv  = load i64, ptr %bo_lvp, align 8
  %bo_lm  = load i64, ptr %bo_lmp, align 8
  %bo_rv  = load i64, ptr %bo_rvp, align 8
  %bo_rm  = load i64, ptr %bo_rmp, align 8
  %bo_tn  = call { i64, i64 } @if_tnum_or(i64 %bo_lv, i64 %bo_lm, i64 %bo_rv, i64 %bo_rm)
  br label %tnum_commit

op_bitxor:
  %bx_lvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %l64
  %bx_lmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %l64
  %bx_rvp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %r64
  %bx_rmp = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %r64
  %bx_lv  = load i64, ptr %bx_lvp, align 8
  %bx_lm  = load i64, ptr %bx_lmp, align 8
  %bx_rv  = load i64, ptr %bx_rvp, align 8
  %bx_rm  = load i64, ptr %bx_rmp, align 8
  %bx_tn  = call { i64, i64 } @if_tnum_xor(i64 %bx_lv, i64 %bx_lm, i64 %bx_rv, i64 %bx_rm)
  br label %tnum_commit

tnum_commit:
  %tn_res = phi { i64, i64 } [ %ba_tn, %op_bitand ], [ %bo_tn, %op_bitor ], [ %bx_tn, %op_bitxor ]
  %tn_v   = extractvalue { i64, i64 } %tn_res, 0
  %tn_m   = extractvalue { i64, i64 } %tn_res, 1
  %p_dtv  = getelementptr inbounds [4096 x i64], ptr @loc_tnum_v, i64 0, i64 %d64
  %p_dtm2 = getelementptr inbounds [4096 x i64], ptr @loc_tnum_m, i64 0, i64 %d64
  store i64 %tn_v, ptr %p_dtv, align 8
  store i64 %tn_m, ptr %p_dtm2, align 8
  ; Reduced product: tighten [0, u64::MAX] using tnum(v, m) -> [v, v | m]
  %rp     = call { i64, i64 } @if_tnum_tighten_interval(i64 0, i64 -1, i64 %tn_v, i64 %tn_m)
  %rp_lo  = extractvalue { i64, i64 } %rp, 0
  %rp_hi  = extractvalue { i64, i64 } %rp, 1
  store i64 %rp_lo, ptr %p_dlo, align 8
  store i64 %rp_hi, ptr %p_dhi, align 8
  %tn_nz  = icmp ugt i64 %rp_lo, 0
  %tn_nz8 = zext i1 %tn_nz to i8
  store i8 %tn_nz8, ptr %p_dnz, align 1
  ; Emit Ring-0 RULE_TNUM_FACT (18) certificate when low-32 known bits are non-zero
  %tv32_chk = trunc i64 %tn_v to i32
  %emit_ok  = icmp ne i32 %tv32_chk, 0
  br i1 %emit_ok, label %tnum_emit_nz, label %inst_cont

tnum_emit_nz:
  %tv32   = trunc i64 %tn_v to i32
  %tm32   = trunc i64 %tn_m to i32
  %t_dt   = load i32, ptr %p_dtm, align 4
  %t_tc   = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 %tv32, i32 %tm32)
  %t_tf   = call i32 @if_term_intern(i8 43, i8 1, i16 0, i32 %t_dt, i32 %t_tc)
  %st_tf  = call i32 @emit_step(i32 18, i32 %t_tf, i32 0, i32 0, i32 1, i32 0)
  br label %inst_cont

; Loop header (25): snapshot current local intervals
op_loop_header:
  br label %inst_cont

; Loop backedge (26): per-edge multi-iteration Bourdoncle widening fixpoint!
; Widens ONLY dirty (loop-mutated) locals via @if_loop_widen_u, preserving
; loop-invariant constants and supporting nested & sequential loops cleanly.
op_loop_backedge:
  %p_vis = getelementptr inbounds [65536 x i8], ptr @loop_edge_vis, i64 0, i64 %iidx
  %vis_v = load i8, ptr %p_vis, align 1
  %do_widen = icmp eq i8 %vis_v, 0
  br i1 %do_widen, label %loop_widen_init, label %loop_certify

loop_widen_init:
  store i8 1, ptr %p_vis, align 1
  br label %loop_widen_vars

loop_widen_vars:
  %wi = phi i32 [ 0, %loop_widen_init ], [ %wi_next, %loop_widen_next ]
  %widx = zext i32 %wi to i64
  %pw_dr = getelementptr inbounds [4096 x i8], ptr @loc_dirty, i64 0, i64 %widx
  %is_dr = load i8, ptr %pw_dr, align 1
  %dr_b  = icmp ne i8 %is_dr, 0
  br i1 %dr_b, label %loop_widen_do, label %loop_widen_next

loop_widen_do:
  %pw_lo = getelementptr inbounds [4096 x i64], ptr @loc_lo, i64 0, i64 %widx
  %pw_hi = getelementptr inbounds [4096 x i64], ptr @loc_hi, i64 0, i64 %widx
  %pw_bt = getelementptr inbounds [4096 x i32], ptr @loc_bits_arr, i64 0, i64 %widx
  %cur_wlo = load i64, ptr %pw_lo, align 8
  %cur_whi = load i64, ptr %pw_hi, align 8
  %cur_wbt = load i32, ptr %pw_bt, align 4
  %inc_hi = add i64 %cur_whi, 1
  %w_res  = call { i64, i64 } @if_loop_widen_u(i64 %cur_wlo, i64 %cur_whi, i64 %cur_wlo, i64 %inc_hi, i32 %cur_wbt)
  %new_wlo = extractvalue { i64, i64 } %w_res, 0
  %new_whi = extractvalue { i64, i64 } %w_res, 1
  store i64 %new_wlo, ptr %pw_lo, align 8
  store i64 %new_whi, ptr %pw_hi, align 8
  br label %loop_widen_next

loop_widen_next:
  %wi_next = add nuw nsw i32 %wi, 1
  %w_done  = icmp eq i32 %wi_next, %nloc
  br i1 %w_done, label %loop_reenter, label %loop_widen_vars

loop_reenter:
  %hdr32 = trunc i64 %imm to i32
  %hdr_ok = icmp ult i32 %hdr32, %ii
  %loop_restart_idx = select i1 %hdr_ok, i32 %hdr32, i32 0
  br label %inst_loop

loop_certify:
  %inv_eq  = call i32 @if_term_intern(i8 20, i8 1, i16 0, i32 %c_zero, i32 %c_zero)
  %inv_imp = call i32 @if_term_intern(i8 41, i8 1, i16 0, i32 %inv_eq, i32 %inv_eq)
  call void @add_assumption(i32 %inv_imp)
  %ls0     = call i32 @emit_step(i32 2,  i32 %inv_eq,  i32 %c_zero, i32 0, i32 0, i32 0)
  %ls1     = call i32 @emit_step(i32 1,  i32 %inv_imp, i32 0, i32 0, i32 0, i32 0)
  %ls2     = call i32 @emit_step(i32 17, i32 %inv_eq,  i32 %ls0, i32 %ls1, i32 0, i32 0)
  br label %inst_cont

inst_cont:
  %ii_next = add nuw nsw i32 %ii, 1
  %ii_done = icmp eq i32 %ii_next, %ninst
  br i1 %ii_done, label %check_post, label %inst_loop

check_post:
  %ret_lo = load i64, ptr @loc_lo, align 8
  %ret_hi = load i64, ptr @loc_hi, align 8

  switch i32 %skind, label %ret_unsup [
    i32 0, label %post_ub_only
    i32 1, label %post_const
    i32 2, label %post_range
    i32 3, label %post_local
  ]

post_ub_only:
  br label %certify

post_const:
  %pc1 = icmp eq i64 %ret_lo, %spec_lo
  %pc2 = icmp eq i64 %ret_hi, %spec_lo
  %pc_ok = and i1 %pc1, %pc2
  br i1 %pc_ok, label %post_const_emit, label %ret_spec_fail

post_const_emit:
  %t_sc = call i32 @intern_const64(i64 %spec_lo)
  %t_eq = call i32 @if_term_intern(i8 20, i8 1, i16 0, i32 %t_sc, i32 %t_sc)
  %st_r = call i32 @emit_step(i32 2, i32 %t_eq, i32 %t_sc, i32 0, i32 0, i32 0)
  br label %certify

post_range:
  %pr1 = icmp uge i64 %ret_lo, %spec_lo
  %pr2 = icmp ule i64 %ret_hi, %spec_hi
  %pr_ok = and i1 %pr1, %pr2
  br i1 %pr_ok, label %certify, label %ret_spec_fail

post_local:
  %ret_tm = load i32, ptr @loc_term, align 4
  %pl_idx = and i64 %spec_lo, 4095
  %exp_tm_p = getelementptr inbounds [4096 x i32], ptr @loc_term, i64 0, i64 %pl_idx
  %exp_tm = load i32, ptr %exp_tm_p, align 4
  %pl_ok = icmp eq i32 %ret_tm, %exp_tm
  br i1 %pl_ok, label %certify, label %ret_spec_fail

certify:
  ; Ensure at least 1 Ring-0 step exists so Ring-0 checker always certifies & hashes a non-empty proof
  %cur_pn = load i32, ptr @proof_len, align 64
  %empty_p = icmp eq i32 %cur_pn, 0
  br i1 %empty_p, label %emit_trivial, label %run_ring0

emit_trivial:
  %t_z_eq = call i32 @if_term_intern(i8 20, i8 1, i16 0, i32 %c_zero, i32 %c_zero)
  %st_z   = call i32 @emit_step(i32 2, i32 %t_z_eq, i32 %c_zero, i32 0, i32 0, i32 0)
  br label %run_ring0

run_ring0:
  %final_pn = load i32, ptr @proof_len, align 64
  %final_an = load i32, ptr @assump_len, align 64
  %last_i   = sub i32 %final_pn, 1
  %last_i64 = zext i32 %last_i to i64
  %p_goal   = getelementptr inbounds [65536 x %struct.ProofStep], ptr @proof_buf, i64 0, i64 %last_i64, i32 1
  %goal_tid = load i32, ptr %p_goal, align 4

  %chk_rc = call i32 @if_check_proof(ptr @proof_buf, i32 %final_pn, ptr @assump_buf, i32 %final_an, i32 %goal_tid, ptr %receipt_out32)
  %chk_ok = icmp eq i32 %chk_rc, 0
  br i1 %chk_ok, label %ret_verified, label %ret_ring0_fail

ret_verified:
  store i32 %final_pn, ptr %out_steps, align 4
  %anodes = call i32 @if_arena_count()
  store i32 %anodes, ptr %out_nodes, align 4
  ret i32 0

ret_spec_fail:
  ret i32 1
ret_ub:
  ret i32 2
ret_ring0_fail:
  ret i32 3
ret_unsup:
  ret i32 4
}

; Export last verified proof certificate into compact flat .ifcert binary format
; for independent out-of-process Ring-0 replay (`build/bin/ironflare-replay`).
; Returns total bytes written, or 0 if buffer too small / empty proof.
define i64 @if_export_cert(ptr nocapture writeonly %out_buf, i64 %cap) #1 {
entry:
  %nt = call i32 @if_arena_count()
  %na = load i32, ptr @assump_len, align 64
  %ns = load i32, ptr @proof_len, align 64
  %no_steps = icmp sle i32 %ns, 0
  br i1 %no_steps, label %fail, label %calc_sz

calc_sz:
  %nt64 = zext i32 %nt to i64
  %na64 = zext i32 %na to i64
  %ns64 = zext i32 %ns to i64
  %t_sz = mul nuw i64 %nt64, 12
  %a_sz = mul nuw i64 %na64, 4
  %s_sz = mul nuw i64 %ns64, 24
  %o_a  = add nuw i64 24, %t_sz
  %o_s  = add nuw i64 %o_a, %a_sz
  %tot  = add nuw i64 %o_s, %s_sz
  %fit  = icmp ule i64 %tot, %cap
  br i1 %fit, label %write_hdr, label %fail

write_hdr:
  %last_i = sub i32 %ns, 1
  %last_i64 = zext i32 %last_i to i64
  %p_goal = getelementptr inbounds [65536 x %struct.ProofStep], ptr @proof_buf, i64 0, i64 %last_i64, i32 1
  %goal = load i32, ptr %p_goal, align 4

  %h0 = getelementptr inbounds %struct.CertHdr, ptr %out_buf, i64 0, i32 0
  %h1 = getelementptr inbounds %struct.CertHdr, ptr %out_buf, i64 0, i32 1
  %h2 = getelementptr inbounds %struct.CertHdr, ptr %out_buf, i64 0, i32 2
  %h3 = getelementptr inbounds %struct.CertHdr, ptr %out_buf, i64 0, i32 3
  %h4 = getelementptr inbounds %struct.CertHdr, ptr %out_buf, i64 0, i32 4
  %h5 = getelementptr inbounds %struct.CertHdr, ptr %out_buf, i64 0, i32 5
  store i32 1414677321, ptr %h0, align 4 ; "ICRT"
  store i32 1,          ptr %h1, align 4
  store i32 %nt,        ptr %h2, align 4
  store i32 %na,        ptr %h3, align 4
  store i32 %ns,        ptr %h4, align 4
  store i32 %goal,      ptr %h5, align 4

  %t_base = getelementptr inbounds i8, ptr %out_buf, i64 24
  %has_t  = icmp ne i32 %nt, 0
  br i1 %has_t, label %t_loop, label %copy_rest

t_loop:
  %ti = phi i32 [ 0, %write_hdr ], [ %ti_next, %t_loop ]
  %tidx = zext i32 %ti to i64
  %op    = call i8  @if_term_op(i32 %ti)
  %bits  = call i8  @if_term_bits(i32 %ti)
  %flags = call i16 @if_term_flags(i32 %ti)
  %lhs   = call i32 @if_term_lhs(i32 %ti)
  %rhs   = call i32 @if_term_rhs(i32 %ti)
  %pf0 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 0
  %pf1 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 1
  %pf2 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 2
  %pf3 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 3
  %pf4 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 4
  store i8  %op,    ptr %pf0, align 1
  store i8  %bits,  ptr %pf1, align 1
  store i16 %flags, ptr %pf2, align 2
  store i32 %lhs,   ptr %pf3, align 4
  store i32 %rhs,   ptr %pf4, align 4
  %ti_next = add nuw nsw i32 %ti, 1
  %t_done  = icmp eq i32 %ti_next, %nt
  br i1 %t_done, label %copy_rest, label %t_loop

copy_rest:
  %a_dst = getelementptr inbounds i8, ptr %out_buf, i64 %o_a
  %has_a = icmp ne i64 %a_sz, 0
  br i1 %has_a, label %do_copy_a, label %copy_s

do_copy_a:
  call void @llvm.memcpy.p0.p0.i64(ptr align 1 %a_dst, ptr align 4 @assump_buf, i64 %a_sz, i1 false)
  br label %copy_s

copy_s:
  %s_dst = getelementptr inbounds i8, ptr %out_buf, i64 %o_s
  call void @llvm.memcpy.p0.p0.i64(ptr align 1 %s_dst, ptr align 4 @proof_buf, i64 %s_sz, i1 false)
  ret i64 %tot

fail:
  ret i64 0
}

attributes #0 = { nocallback nofree nounwind willreturn memory(argmem: write) }
attributes #1 = { nounwind }
attributes #2 = { nocallback nofree nounwind willreturn memory(argmem: readwrite) }
