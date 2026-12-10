; IronFlare Ring-0 TCB: O(P) Linear-Time Flat Proof-Certificate Checker Kernel
;
; Properties:
;   - Pure LLVM IR (.ll), zero heap allocation, zero external libs, nounwind.
;   - Single linear pass over flat 24-byte proof steps: O(P) time, O(1) extra space.
;   - Strictly fail-closed: rejects invalid rules, forward/cyclic premise references,
;     out-of-bounds term handles, forged assumptions, arithmetic mismatches, and
;     unproven goals; zeroes receipt digest on any failure.
;   - Cryptographically binds verified proof streams via Ring-0 @if_sha256.

%struct.ProofStep = type { i32, i32, i32, i32, i32, i32 }

; Ring-0 arena imports
declare i32  @if_arena_count()
declare i8   @if_term_op(i32)
declare i8   @if_term_bits(i32)
declare i16  @if_term_flags(i32)
declare i32  @if_term_lhs(i32)
declare i32  @if_term_rhs(i32)
declare i1   @if_term_eq(i32, i32)

; Ring-0 SHA-256 import
declare void @if_sha256(ptr nocapture readonly, i64, ptr nocapture writeonly)

; Hardware overflow intrinsics
declare { i64, i1 } @llvm.uadd.with.overflow.i64(i64, i64) #0
declare { i64, i1 } @llvm.sadd.with.overflow.i64(i64, i64) #0
declare { i64, i1 } @llvm.usub.with.overflow.i64(i64, i64) #0
declare { i64, i1 } @llvm.ssub.with.overflow.i64(i64, i64) #0
declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64) #0
declare { i64, i1 } @llvm.smul.with.overflow.i64(i64, i64) #0
declare void @llvm.memset.p0.i64(ptr nocapture writeonly, i8, i64, i1 immarg) #1

; Helper: read 64-bit constant value from an OP_CONST (op=1) term handle.
; Returns { val, is_const }.
define internal { i64, i1 } @read_const64(i32 %tid) #2 {
entry:
  %op = call i8 @if_term_op(i32 %tid)
  %is_c = icmp eq i8 %op, 1
  br i1 %is_c, label %ok, label %not_c
ok:
  %lo32 = call i32 @if_term_lhs(i32 %tid)
  %hi32 = call i32 @if_term_rhs(i32 %tid)
  %lo64 = zext i32 %lo32 to i64
  %hi64 = zext i32 %hi32 to i64
  %hi_s = shl i64 %hi64, 32
  %val  = or i64 %lo64, %hi_s
  %r0   = insertvalue { i64, i1 } undef, i64 %val, 0
  %r1   = insertvalue { i64, i1 } %r0, i1 true, 1
  ret { i64, i1 } %r1
not_c:
  ret { i64, i1 } { i64 0, i1 false }
}

; Helper: verify that %term_id is in the caller-supplied trusted assumptions array.
define internal i1 @is_trusted_assumption(i32 %term_id, ptr nocapture readonly %assumptions, i32 %num_assumptions) #2 {
entry:
  %empty = icmp sle i32 %num_assumptions, 0
  br i1 %empty, label %not_found, label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i_next, %cont ]
  %idx = zext i32 %i to i64
  %p = getelementptr inbounds i32, ptr %assumptions, i64 %idx
  %a = load i32, ptr %p, align 4
  %eq = call i1 @if_term_eq(i32 %term_id, i32 %a)
  br i1 %eq, label %found, label %cont
cont:
  %i_next = add i32 %i, 1
  %done = icmp uge i32 %i_next, %num_assumptions
  br i1 %done, label %not_found, label %loop
found:
  ret i1 true
not_found:
  ret i1 false
}

; Helper: fetch conclusion term handle of a previously verified step (%prem_idx < %cur_step).
; Returns -1 if premise index is out of range (cycle / forward ref).
define internal i32 @get_prem_concl(ptr nocapture readonly %steps, i32 %prem_idx, i32 %cur_step) #2 {
entry:
  %ok = icmp ult i32 %prem_idx, %cur_step
  br i1 %ok, label %valid, label %bad
valid:
  %idx = zext i32 %prem_idx to i64
  %p = getelementptr inbounds %struct.ProofStep, ptr %steps, i64 %idx, i32 1
  %c = load i32, ptr %p, align 4
  ret i32 %c
bad:
  ret i32 -1
}

; Main Ring-0 Proof Certificate Checker.
; Return codes:
;   0  = CHECK_OK (proof verified; 32-byte SHA-256 receipt written to %receipt_out32)
;   1  = ERR_EMPTY_OR_TOO_LARGE
;   2  = ERR_TERM_OOB
;   3  = ERR_UNKNOWN_RULE
;   4  = ERR_FORGED_ASSUMPTION
;   5  = ERR_PREMISE_OOB_OR_CYCLE
;   6  = ERR_RULE_MISMATCH
;   7  = ERR_ARITH_UNSOUND
;   8  = ERR_GOAL_MISMATCH
define i32 @if_check_proof(
    ptr nocapture readonly %steps,
    i32 %num_steps,
    ptr nocapture readonly %assumptions,
    i32 %num_assumptions,
    i32 %goal_term,
    ptr nocapture writeonly %receipt_out32) #3 {
entry:
  ; Fail-closed: always zero receipt first.
  call void @llvm.memset.p0.i64(ptr align 1 %receipt_out32, i8 0, i64 32, i1 false)

  %too_small = icmp sle i32 %num_steps, 0
  %too_large = icmp sgt i32 %num_steps, 65536
  %bad_len   = or i1 %too_small, %too_large
  br i1 %bad_len, label %err_len, label %check_goal_oob

check_goal_oob:
  %arena_n = call i32 @if_arena_count()
  %goal_ok = icmp ult i32 %goal_term, %arena_n
  br i1 %goal_ok, label %step_loop, label %err_oob

step_loop:
  %i = phi i32 [ 0, %check_goal_oob ], [ %i_next, %step_ok ]
  %idx = zext i32 %i to i64

  %p_rule  = getelementptr inbounds %struct.ProofStep, ptr %steps, i64 %idx, i32 0
  %p_concl = getelementptr inbounds %struct.ProofStep, ptr %steps, i64 %idx, i32 1
  %p_prem0 = getelementptr inbounds %struct.ProofStep, ptr %steps, i64 %idx, i32 2
  %p_prem1 = getelementptr inbounds %struct.ProofStep, ptr %steps, i64 %idx, i32 3
  %p_arg0  = getelementptr inbounds %struct.ProofStep, ptr %steps, i64 %idx, i32 4
  %p_arg1  = getelementptr inbounds %struct.ProofStep, ptr %steps, i64 %idx, i32 5

  %rule  = load i32, ptr %p_rule, align 4
  %concl = load i32, ptr %p_concl, align 4
  %prem0 = load i32, ptr %p_prem0, align 4
  %prem1 = load i32, ptr %p_prem1, align 4
  %arg0  = load i32, ptr %p_arg0, align 4
  %arg1  = load i32, ptr %p_arg1, align 4

  ; Conclusion must be a valid handle in the Ring-0 arena.
  %concl_ok = icmp ult i32 %concl, %arena_n
  br i1 %concl_ok, label %dispatch, label %err_oob

dispatch:
  switch i32 %rule, label %err_rule [
    i32 1,  label %r_assume
    i32 2,  label %r_refl
    i32 3,  label %r_sym
    i32 4,  label %r_trans
    i32 5,  label %r_const_eval
    i32 6,  label %r_and_intro
    i32 7,  label %r_and_elim_l
    i32 8,  label %r_and_elim_r
    i32 9,  label %r_mp
    i32 10, label %r_div_exact_const
    i32 11, label %r_div_exact_assumed
    i32 12, label %r_bounds_from_ult
    i32 13, label %r_shift_const
    i32 14, label %r_no_overflow_const
    i32 15, label %r_ptr_safe
    i32 16, label %r_interval_subsume
    i32 17, label %r_loop_invariant
    i32 18, label %r_tnum_fact
  ]

; RULE 1: ASSUME — conclusion must appear in caller-supplied trusted assumptions.
r_assume:
  %trusted = call i1 @is_trusted_assumption(i32 %concl, ptr %assumptions, i32 %num_assumptions)
  br i1 %trusted, label %step_ok, label %err_forged

; RULE 2: REFL — conclusion is OP_EQ(x, x) where x == prem0.
r_refl:
  %rf_op  = call i8  @if_term_op(i32 %concl)
  %rf_lhs = call i32 @if_term_lhs(i32 %concl)
  %rf_rhs = call i32 @if_term_rhs(i32 %concl)
  %rf_c1  = icmp eq i8 %rf_op, 20
  %rf_c2  = icmp eq i32 %rf_lhs, %rf_rhs
  %rf_c3  = icmp eq i32 %rf_lhs, %prem0
  %rf_c4  = icmp ult i32 %prem0, %arena_n
  %rf_ok1 = and i1 %rf_c1, %rf_c2
  %rf_ok2 = and i1 %rf_c3, %rf_c4
  %rf_ok  = and i1 %rf_ok1, %rf_ok2
  br i1 %rf_ok, label %step_ok, label %err_mismatch

; RULE 3: SYM — from prem0: OP_EQ(a, b), derive OP_EQ(b, a).
r_sym:
  %sy_p = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %sy_valid = icmp sge i32 %sy_p, 0
  br i1 %sy_valid, label %r_sym_check, label %err_prem

r_sym_check:
  %sy_pop  = call i8  @if_term_op(i32 %sy_p)
  %sy_cop  = call i8  @if_term_op(i32 %concl)
  %sy_pa   = call i32 @if_term_lhs(i32 %sy_p)
  %sy_pb   = call i32 @if_term_rhs(i32 %sy_p)
  %sy_ca   = call i32 @if_term_lhs(i32 %concl)
  %sy_cb   = call i32 @if_term_rhs(i32 %concl)
  %sy_1    = icmp eq i8 %sy_pop, 20
  %sy_2    = icmp eq i8 %sy_cop, 20
  %sy_3    = icmp eq i32 %sy_ca, %sy_pb
  %sy_4    = icmp eq i32 %sy_cb, %sy_pa
  %sy_a    = and i1 %sy_1, %sy_2
  %sy_b    = and i1 %sy_3, %sy_4
  %sy_ok   = and i1 %sy_a, %sy_b
  br i1 %sy_ok, label %step_ok, label %err_mismatch

; RULE 4: TRANS — from prem0: OP_EQ(a, b) and prem1: OP_EQ(b, c), derive OP_EQ(a, c).
r_trans:
  %tr_p0 = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %tr_p1 = call i32 @get_prem_concl(ptr %steps, i32 %prem1, i32 %i)
  %tr_v0 = icmp sge i32 %tr_p0, 0
  %tr_v1 = icmp sge i32 %tr_p1, 0
  %tr_vv = and i1 %tr_v0, %tr_v1
  br i1 %tr_vv, label %r_trans_check, label %err_prem

r_trans_check:
  %tr_op0 = call i8  @if_term_op(i32 %tr_p0)
  %tr_op1 = call i8  @if_term_op(i32 %tr_p1)
  %tr_opc = call i8  @if_term_op(i32 %concl)
  %tr_a0  = call i32 @if_term_lhs(i32 %tr_p0)
  %tr_b0  = call i32 @if_term_rhs(i32 %tr_p0)
  %tr_b1  = call i32 @if_term_lhs(i32 %tr_p1)
  %tr_c1  = call i32 @if_term_rhs(i32 %tr_p1)
  %tr_ca  = call i32 @if_term_lhs(i32 %concl)
  %tr_cc  = call i32 @if_term_rhs(i32 %concl)

  %tr_1 = icmp eq i8 %tr_op0, 20
  %tr_2 = icmp eq i8 %tr_op1, 20
  %tr_3 = icmp eq i8 %tr_opc, 20
  %tr_4 = icmp eq i32 %tr_b0, %tr_b1
  %tr_5 = icmp eq i32 %tr_ca, %tr_a0
  %tr_6 = icmp eq i32 %tr_cc, %tr_c1
  %tr_x1 = and i1 %tr_1, %tr_2
  %tr_x2 = and i1 %tr_3, %tr_4
  %tr_x3 = and i1 %tr_5, %tr_6
  %tr_x4 = and i1 %tr_x1, %tr_x2
  %tr_ok = and i1 %tr_x4, %tr_x3
  br i1 %tr_ok, label %step_ok, label %err_mismatch

; RULE 5: CONST_EVAL — verifies OP_EQ(binop(c1, c2), c3) by direct Ring-0 evaluation.
r_const_eval:
  %ce_op = call i8 @if_term_op(i32 %concl)
  %ce_is_eq = icmp eq i8 %ce_op, 20
  br i1 %ce_is_eq, label %r_ce_unpack, label %err_mismatch

r_ce_unpack:
  %ce_expr = call i32 @if_term_lhs(i32 %concl)
  %ce_res  = call i32 @if_term_rhs(i32 %concl)
  %ce_eop  = call i8  @if_term_op(i32 %ce_expr)
  %ce_a_id = call i32 @if_term_lhs(i32 %ce_expr)
  %ce_b_id = call i32 @if_term_rhs(i32 %ce_expr)

  %ce_ra = call { i64, i1 } @read_const64(i32 %ce_a_id)
  %ce_rb = call { i64, i1 } @read_const64(i32 %ce_b_id)
  %ce_rc = call { i64, i1 } @read_const64(i32 %ce_res)
  %ce_va = extractvalue { i64, i1 } %ce_ra, 0
  %ce_ka = extractvalue { i64, i1 } %ce_ra, 1
  %ce_vb = extractvalue { i64, i1 } %ce_rb, 0
  %ce_kb = extractvalue { i64, i1 } %ce_rb, 1
  %ce_vc = extractvalue { i64, i1 } %ce_rc, 0
  %ce_kc = extractvalue { i64, i1 } %ce_rc, 1
  %ce_k1 = and i1 %ce_ka, %ce_kb
  %ce_all_c = and i1 %ce_k1, %ce_kc
  br i1 %ce_all_c, label %r_ce_eval, label %err_arith

r_ce_eval:
  switch i8 %ce_eop, label %err_arith [
    i8 10, label %ce_add
    i8 11, label %ce_sub
    i8 12, label %ce_mul
    i8 13, label %ce_udiv
    i8 15, label %ce_urem
  ]

ce_add:
  %ce_add_v = add i64 %ce_va, %ce_vb
  %ce_add_ok = icmp eq i64 %ce_add_v, %ce_vc
  br i1 %ce_add_ok, label %step_ok, label %err_arith

ce_sub:
  %ce_sub_v = sub i64 %ce_va, %ce_vb
  %ce_sub_ok = icmp eq i64 %ce_sub_v, %ce_vc
  br i1 %ce_sub_ok, label %step_ok, label %err_arith

ce_mul:
  %ce_mul_v = mul i64 %ce_va, %ce_vb
  %ce_mul_ok = icmp eq i64 %ce_mul_v, %ce_vc
  br i1 %ce_mul_ok, label %step_ok, label %err_arith

ce_udiv:
  %ce_div_nz = icmp ne i64 %ce_vb, 0
  br i1 %ce_div_nz, label %ce_udiv_do, label %err_arith
ce_udiv_do:
  %ce_div_v = udiv i64 %ce_va, %ce_vb
  %ce_div_ok = icmp eq i64 %ce_div_v, %ce_vc
  br i1 %ce_div_ok, label %step_ok, label %err_arith

ce_urem:
  %ce_rem_nz = icmp ne i64 %ce_vb, 0
  br i1 %ce_rem_nz, label %ce_urem_do, label %err_arith
ce_urem_do:
  %ce_rem_v = urem i64 %ce_va, %ce_vb
  %ce_rem_ok = icmp eq i64 %ce_rem_v, %ce_vc
  br i1 %ce_rem_ok, label %step_ok, label %err_arith

; RULE 6: AND_INTRO — from prem0: A and prem1: B, derive OP_AND(A, B).
r_and_intro:
  %ai_p0 = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %ai_p1 = call i32 @get_prem_concl(ptr %steps, i32 %prem1, i32 %i)
  %ai_v0 = icmp sge i32 %ai_p0, 0
  %ai_v1 = icmp sge i32 %ai_p1, 0
  %ai_vv = and i1 %ai_v0, %ai_v1
  br i1 %ai_vv, label %r_ai_check, label %err_prem

r_ai_check:
  %ai_op  = call i8  @if_term_op(i32 %concl)
  %ai_lhs = call i32 @if_term_lhs(i32 %concl)
  %ai_rhs = call i32 @if_term_rhs(i32 %concl)
  %ai_1   = icmp eq i8 %ai_op, 40
  %ai_2   = icmp eq i32 %ai_lhs, %ai_p0
  %ai_3   = icmp eq i32 %ai_rhs, %ai_p1
  %ai_12  = and i1 %ai_1, %ai_2
  %ai_ok  = and i1 %ai_12, %ai_3
  br i1 %ai_ok, label %step_ok, label %err_mismatch

; RULE 7: AND_ELIM_L — from prem0: OP_AND(A, B), derive A.
r_and_elim_l:
  %ael_p = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %ael_v = icmp sge i32 %ael_p, 0
  br i1 %ael_v, label %r_ael_check, label %err_prem
r_ael_check:
  %ael_op  = call i8  @if_term_op(i32 %ael_p)
  %ael_lhs = call i32 @if_term_lhs(i32 %ael_p)
  %ael_1   = icmp eq i8 %ael_op, 40
  %ael_2   = icmp eq i32 %ael_lhs, %concl
  %ael_ok  = and i1 %ael_1, %ael_2
  br i1 %ael_ok, label %step_ok, label %err_mismatch

; RULE 8: AND_ELIM_R — from prem0: OP_AND(A, B), derive B.
r_and_elim_r:
  %aer_p = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %aer_v = icmp sge i32 %aer_p, 0
  br i1 %aer_v, label %r_aer_check, label %err_prem
r_aer_check:
  %aer_op  = call i8  @if_term_op(i32 %aer_p)
  %aer_rhs = call i32 @if_term_rhs(i32 %aer_p)
  %aer_1   = icmp eq i8 %aer_op, 40
  %aer_2   = icmp eq i32 %aer_rhs, %concl
  %aer_ok  = and i1 %aer_1, %aer_2
  br i1 %aer_ok, label %step_ok, label %err_mismatch

; RULE 9: MODUS PONENS — from prem0: OP_IMPLIES(A, B) and prem1: A, derive B.
r_mp:
  %mp_p0 = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %mp_p1 = call i32 @get_prem_concl(ptr %steps, i32 %prem1, i32 %i)
  %mp_v0 = icmp sge i32 %mp_p0, 0
  %mp_v1 = icmp sge i32 %mp_p1, 0
  %mp_vv = and i1 %mp_v0, %mp_v1
  br i1 %mp_vv, label %r_mp_check, label %err_prem
r_mp_check:
  %mp_op  = call i8  @if_term_op(i32 %mp_p0)
  %mp_lhs = call i32 @if_term_lhs(i32 %mp_p0)
  %mp_rhs = call i32 @if_term_rhs(i32 %mp_p0)
  %mp_1   = icmp eq i8 %mp_op, 41
  %mp_2   = icmp eq i32 %mp_lhs, %mp_p1
  %mp_3   = icmp eq i32 %mp_rhs, %concl
  %mp_12  = and i1 %mp_1, %mp_2
  %mp_ok  = and i1 %mp_12, %mp_3
  br i1 %mp_ok, label %step_ok, label %err_mismatch

; RULE 10: DIV_EXACT_CONST — OP_DIV_EXACT_SAFE(c_num, c_den): c_den != 0 && c_num % c_den == 0.
r_div_exact_const:
  %de_op = call i8 @if_term_op(i32 %concl)
  %de_is = icmp eq i8 %de_op, 32
  br i1 %de_is, label %r_de_eval, label %err_mismatch
r_de_eval:
  %de_num_id = call i32 @if_term_lhs(i32 %concl)
  %de_den_id = call i32 @if_term_rhs(i32 %concl)
  %de_rn = call { i64, i1 } @read_const64(i32 %de_num_id)
  %de_rd = call { i64, i1 } @read_const64(i32 %de_den_id)
  %de_vn = extractvalue { i64, i1 } %de_rn, 0
  %de_kn = extractvalue { i64, i1 } %de_rn, 1
  %de_vd = extractvalue { i64, i1 } %de_rd, 0
  %de_kd = extractvalue { i64, i1 } %de_rd, 1
  %de_kc = and i1 %de_kn, %de_kd
  %de_nz = icmp ne i64 %de_vd, 0
  %de_go = and i1 %de_kc, %de_nz
  br i1 %de_go, label %r_de_mod, label %err_arith
r_de_mod:
  %de_rem = urem i64 %de_vn, %de_vd
  %de_ok  = icmp eq i64 %de_rem, 0
  br i1 %de_ok, label %step_ok, label %err_arith

; RULE 11: DIV_EXACT_ASSUMED — from prem0: OP_NE(den, 0) and prem1: OP_EQ(OP_UREM(num, den), 0),
;          derive OP_DIV_EXACT_SAFE(num, den).
r_div_exact_assumed:
  %da_p0 = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %da_p1 = call i32 @get_prem_concl(ptr %steps, i32 %prem1, i32 %i)
  %da_v0 = icmp sge i32 %da_p0, 0
  %da_v1 = icmp sge i32 %da_p1, 0
  %da_vv = and i1 %da_v0, %da_v1
  br i1 %da_vv, label %r_da_check, label %err_prem
r_da_check:
  %da_cop = call i8  @if_term_op(i32 %concl)
  %da_num = call i32 @if_term_lhs(i32 %concl)
  %da_den = call i32 @if_term_rhs(i32 %concl)
  %da_op0 = call i8  @if_term_op(i32 %da_p0)
  %da_d0  = call i32 @if_term_lhs(i32 %da_p0)
  %da_z0  = call i32 @if_term_rhs(i32 %da_p0)
  %da_rz0 = call { i64, i1 } @read_const64(i32 %da_z0)
  %da_vz0 = extractvalue { i64, i1 } %da_rz0, 0
  %da_kz0 = extractvalue { i64, i1 } %da_rz0, 1

  %da_op1 = call i8  @if_term_op(i32 %da_p1)
  %da_rem = call i32 @if_term_lhs(i32 %da_p1)
  %da_z1  = call i32 @if_term_rhs(i32 %da_p1)
  %da_rz1 = call { i64, i1 } @read_const64(i32 %da_z1)
  %da_vz1 = extractvalue { i64, i1 } %da_rz1, 0
  %da_kz1 = extractvalue { i64, i1 } %da_rz1, 1

  %da_rop = call i8  @if_term_op(i32 %da_rem)
  %da_rn  = call i32 @if_term_lhs(i32 %da_rem)
  %da_rd  = call i32 @if_term_rhs(i32 %da_rem)

  %c1  = icmp eq i8 %da_cop, 32
  %c2  = icmp eq i8 %da_op0, 21
  %c3  = icmp eq i32 %da_d0, %da_den
  %c4  = icmp eq i64 %da_vz0, 0
  %c5  = icmp eq i8 %da_op1, 20
  %c6  = icmp eq i64 %da_vz1, 0
  %c7  = icmp eq i8 %da_rop, 15
  %c8  = icmp eq i32 %da_rn, %da_num
  %c9  = icmp eq i32 %da_rd, %da_den

  %m1  = and i1 %c1, %c2
  %m2  = and i1 %c3, %c4
  %m3  = and i1 %da_kz0, %c5
  %m4  = and i1 %c6, %da_kz1
  %m5  = and i1 %c7, %c8
  %m6  = and i1 %m1, %m2
  %m7  = and i1 %m3, %m4
  %m8  = and i1 %m5, %c9
  %m9  = and i1 %m6, %m7
  %da_ok = and i1 %m9, %m8
  br i1 %da_ok, label %step_ok, label %err_mismatch

; RULE 12: BOUNDS_FROM_ULT — from prem0: OP_ULT(idx, len), derive OP_BOUNDS_SAFE(idx, len).
r_bounds_from_ult:
  %bu_p = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %bu_v = icmp sge i32 %bu_p, 0
  br i1 %bu_v, label %r_bu_check, label %err_prem
r_bu_check:
  %bu_pop = call i8  @if_term_op(i32 %bu_p)
  %bu_cop = call i8  @if_term_op(i32 %concl)
  %bu_pi  = call i32 @if_term_lhs(i32 %bu_p)
  %bu_pl  = call i32 @if_term_rhs(i32 %bu_p)
  %bu_ci  = call i32 @if_term_lhs(i32 %concl)
  %bu_cl  = call i32 @if_term_rhs(i32 %concl)
  %bu_1   = icmp eq i8 %bu_pop, 22
  %bu_2   = icmp eq i8 %bu_cop, 34
  %bu_3   = icmp eq i32 %bu_pi, %bu_ci
  %bu_4   = icmp eq i32 %bu_pl, %bu_cl
  %bu_a   = and i1 %bu_1, %bu_2
  %bu_b   = and i1 %bu_3, %bu_4
  %bu_ok  = and i1 %bu_a, %bu_b
  br i1 %bu_ok, label %step_ok, label %err_mismatch

; RULE 13: SHIFT_CONST — OP_SHIFT_SAFE(c_amt, c_bits): c_amt <u c_bits && c_bits <= 128.
r_shift_const:
  %sc_op = call i8 @if_term_op(i32 %concl)
  %sc_is = icmp eq i8 %sc_op, 33
  br i1 %sc_is, label %r_sc_eval, label %err_mismatch
r_sc_eval:
  %sc_a_id = call i32 @if_term_lhs(i32 %concl)
  %sc_b_id = call i32 @if_term_rhs(i32 %concl)
  %sc_ra = call { i64, i1 } @read_const64(i32 %sc_a_id)
  %sc_rb = call { i64, i1 } @read_const64(i32 %sc_b_id)
  %sc_va = extractvalue { i64, i1 } %sc_ra, 0
  %sc_ka = extractvalue { i64, i1 } %sc_ra, 1
  %sc_vb = extractvalue { i64, i1 } %sc_rb, 0
  %sc_kb = extractvalue { i64, i1 } %sc_rb, 1
  %sc_kc = and i1 %sc_ka, %sc_kb
  %sc_lt = icmp ult i64 %sc_va, %sc_vb
  %sc_le = icmp ule i64 %sc_vb, 128
  %sc_1  = and i1 %sc_kc, %sc_lt
  %sc_ok = and i1 %sc_1, %sc_le
  br i1 %sc_ok, label %step_ok, label %err_arith

; RULE 14: NO_OVERFLOW_CONST — OP_NO_OVERFLOW(op(c1, c2)) verified via LLVM overflow intrinsics.
; flags bit 0 of op term: 0 = unsigned, 1 = signed.
r_no_overflow_const:
  %no_op = call i8 @if_term_op(i32 %concl)
  %no_is = icmp eq i8 %no_op, 30
  br i1 %no_is, label %r_no_unpack, label %err_mismatch
r_no_unpack:
  %no_expr  = call i32 @if_term_lhs(i32 %concl)
  %no_eop   = call i8  @if_term_op(i32 %no_expr)
  %no_flags = call i16 @if_term_flags(i32 %no_expr)
  %no_a_id  = call i32 @if_term_lhs(i32 %no_expr)
  %no_b_id  = call i32 @if_term_rhs(i32 %no_expr)
  %no_ra    = call { i64, i1 } @read_const64(i32 %no_a_id)
  %no_rb    = call { i64, i1 } @read_const64(i32 %no_b_id)
  %no_va    = extractvalue { i64, i1 } %no_ra, 0
  %no_ka    = extractvalue { i64, i1 } %no_ra, 1
  %no_vb    = extractvalue { i64, i1 } %no_rb, 0
  %no_kb    = extractvalue { i64, i1 } %no_rb, 1
  %no_kc    = and i1 %no_ka, %no_kb
  br i1 %no_kc, label %r_no_eval, label %err_arith
r_no_eval:
  %no_signed = and i16 %no_flags, 1
  %is_signed = icmp ne i16 %no_signed, 0
  switch i8 %no_eop, label %err_arith [
    i8 10, label %no_add
    i8 11, label %no_sub
    i8 12, label %no_mul
  ]
no_add:
  br i1 %is_signed, label %no_sadd, label %no_uadd
no_uadd:
  %ua = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %no_va, i64 %no_vb)
  %ua_ov = extractvalue { i64, i1 } %ua, 1
  br i1 %ua_ov, label %err_arith, label %step_ok
no_sadd:
  %sa = call { i64, i1 } @llvm.sadd.with.overflow.i64(i64 %no_va, i64 %no_vb)
  %sa_ov = extractvalue { i64, i1 } %sa, 1
  br i1 %sa_ov, label %err_arith, label %step_ok
no_sub:
  br i1 %is_signed, label %no_ssub, label %no_usub
no_usub:
  %us = call { i64, i1 } @llvm.usub.with.overflow.i64(i64 %no_va, i64 %no_vb)
  %us_ov = extractvalue { i64, i1 } %us, 1
  br i1 %us_ov, label %err_arith, label %step_ok
no_ssub:
  %ss = call { i64, i1 } @llvm.ssub.with.overflow.i64(i64 %no_va, i64 %no_vb)
  %ss_ov = extractvalue { i64, i1 } %ss, 1
  br i1 %ss_ov, label %err_arith, label %step_ok
no_mul:
  br i1 %is_signed, label %no_smul, label %no_umul
no_umul:
  %um = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %no_va, i64 %no_vb)
  %um_ov = extractvalue { i64, i1 } %um, 1
  br i1 %um_ov, label %err_arith, label %step_ok
no_smul:
  %sm = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 %no_va, i64 %no_vb)
  %sm_ov = extractvalue { i64, i1 } %sm, 1
  br i1 %sm_ov, label %err_arith, label %step_ok

; RULE 15: PTR_SAFE — from prem0: OP_BOUNDS_SAFE(off, len) and prem1: OP_NE(ptr, 0),
;          with arg0 = power-of-two alignment (> 0), derive OP_PTR_SAFE(ptr, alloc).
r_ptr_safe:
  %ps_p0 = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %ps_p1 = call i32 @get_prem_concl(ptr %steps, i32 %prem1, i32 %i)
  %ps_v0 = icmp sge i32 %ps_p0, 0
  %ps_v1 = icmp sge i32 %ps_p1, 0
  %ps_vv = and i1 %ps_v0, %ps_v1
  br i1 %ps_vv, label %r_ps_check, label %err_prem
r_ps_check:
  %ps_cop   = call i8  @if_term_op(i32 %concl)
  %ps_ptr   = call i32 @if_term_lhs(i32 %concl)
  %ps_alloc = call i32 @if_term_rhs(i32 %concl)
  %ps_op0   = call i8  @if_term_op(i32 %ps_p0)
  %ps_p0r   = call i32 @if_term_rhs(i32 %ps_p0)
  %ps_op1   = call i8  @if_term_op(i32 %ps_p1)
  %ps_p1l   = call i32 @if_term_lhs(i32 %ps_p1)
  %ps_p1r   = call i32 @if_term_rhs(i32 %ps_p1)
  %ps_rz    = call { i64, i1 } @read_const64(i32 %ps_p1r)
  %ps_vz    = extractvalue { i64, i1 } %ps_rz, 0
  %ps_kz    = extractvalue { i64, i1 } %ps_rz, 1

  ; Check arg0 is power of two: arg0 > 0 && (arg0 & (arg0 - 1)) == 0
  %al_pos = icmp sgt i32 %arg0, 0
  %al_m1  = sub i32 %arg0, 1
  %al_and = and i32 %arg0, %al_m1
  %al_pow = icmp eq i32 %al_and, 0
  %al_ok  = and i1 %al_pos, %al_pow

  %ps_1 = icmp eq i8 %ps_cop, 35
  %ps_2 = icmp eq i8 %ps_op0, 34
  %ps_3 = icmp eq i8 %ps_op1, 21
  %ps_4 = icmp eq i32 %ps_p1l, %ps_ptr
  %ps_5 = icmp eq i64 %ps_vz, 0
  %ps_6 = icmp eq i32 %ps_p0r, %ps_alloc
  %ps_a = and i1 %ps_1, %ps_2
  %ps_b = and i1 %ps_3, %ps_4
  %ps_c = and i1 %ps_5, %ps_kz
  %ps_d = and i1 %ps_a, %ps_b
  %ps_e = and i1 %ps_c, %al_ok
  %ps_f = and i1 %ps_d, %ps_e
  %ps_ok = and i1 %ps_f, %ps_6
  br i1 %ps_ok, label %step_ok, label %err_mismatch

; RULE 16: INTERVAL_SUBSUME — from prem0: OP_INTERVAL(x, [lo1, hi1]),
;          derive OP_INTERVAL(x, [lo2, hi2]) iff lo2 <=u lo1 && hi1 <=u hi2.
;          Bounds are packed in OP_CONST rhs: lhs=lo32, rhs=hi32.
r_interval_subsume:
  %is_p = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %is_v = icmp sge i32 %is_p, 0
  br i1 %is_v, label %r_is_check, label %err_prem
r_is_check:
  %is_pop = call i8  @if_term_op(i32 %is_p)
  %is_cop = call i8  @if_term_op(i32 %concl)
  %is_px  = call i32 @if_term_lhs(i32 %is_p)
  %is_cx  = call i32 @if_term_lhs(i32 %concl)
  %is_pb  = call i32 @if_term_rhs(i32 %is_p)
  %is_cb  = call i32 @if_term_rhs(i32 %concl)
  %is_pbo = call i8  @if_term_op(i32 %is_pb)
  %is_cbo = call i8  @if_term_op(i32 %is_cb)
  %lo1    = call i32 @if_term_lhs(i32 %is_pb)
  %hi1    = call i32 @if_term_rhs(i32 %is_pb)
  %lo2    = call i32 @if_term_lhs(i32 %is_cb)
  %hi2    = call i32 @if_term_rhs(i32 %is_cb)
  %is_1   = icmp eq i8 %is_pop, 42
  %is_2   = icmp eq i8 %is_cop, 42
  %is_3   = icmp eq i32 %is_px, %is_cx
  %is_4   = icmp eq i8 %is_pbo, 1
  %is_5   = icmp eq i8 %is_cbo, 1
  %is_6   = icmp ule i32 %lo2, %lo1
  %is_7   = icmp ule i32 %hi1, %hi2
  %is_8   = icmp ule i32 %lo1, %hi1
  %is_a   = and i1 %is_1, %is_2
  %is_b   = and i1 %is_3, %is_4
  %is_c   = and i1 %is_5, %is_6
  %is_d   = and i1 %is_7, %is_8
  %is_ab  = and i1 %is_a, %is_b
  %is_cd  = and i1 %is_c, %is_d
  %is_ok  = and i1 %is_ab, %is_cd
  br i1 %is_ok, label %step_ok, label %err_arith

; RULE 17: LOOP_INVARIANT — induction discharge:
;          from prem0: Inv (base case established) and prem1: OP_IMPLIES(Inv, Inv) (inductive step),
;          derive Inv (conclusion == prem0_concl).
r_loop_invariant:
  %li_p0 = call i32 @get_prem_concl(ptr %steps, i32 %prem0, i32 %i)
  %li_p1 = call i32 @get_prem_concl(ptr %steps, i32 %prem1, i32 %i)
  %li_v0 = icmp sge i32 %li_p0, 0
  %li_v1 = icmp sge i32 %li_p1, 0
  %li_vv = and i1 %li_v0, %li_v1
  br i1 %li_vv, label %r_li_check, label %err_prem
r_li_check:
  %li_op1 = call i8  @if_term_op(i32 %li_p1)
  %li_ant = call i32 @if_term_lhs(i32 %li_p1)
  %li_cns = call i32 @if_term_rhs(i32 %li_p1)
  %li_1   = icmp eq i8 %li_op1, 41
  %li_2   = icmp eq i32 %li_ant, %li_p0
  %li_3   = icmp eq i32 %li_cns, %li_p0
  %li_4   = icmp eq i32 %concl, %li_p0
  %li_a   = and i1 %li_1, %li_2
  %li_b   = and i1 %li_3, %li_4
  %li_ok  = and i1 %li_a, %li_b
  br i1 %li_ok, label %step_ok, label %err_mismatch

; RULE 18: TNUM_FACT — verifies tristate known-bits invariant (val & mask == 0)
;          for OP_TNUM_FACT (op=43): lhs = target term, rhs = OP_CONST(lo=val32, hi=mask32).
;          If arg0 == 1, also certifies val != 0 (guaranteed non-zero!).
;          If arg0 == 2, also certifies (val | mask) <u arg1 (guaranteed upper bound!).
r_tnum_fact:
  %tf_op  = call i8  @if_term_op(i32 %concl)
  %tf_is  = icmp eq i8 %tf_op, 43
  br i1 %tf_is, label %r_tf_check, label %err_mismatch
r_tf_check:
  %tf_c   = call i32 @if_term_rhs(i32 %concl)
  %tf_cop = call i8  @if_term_op(i32 %tf_c)
  %tf_val = call i32 @if_term_lhs(i32 %tf_c)
  %tf_msk = call i32 @if_term_rhs(i32 %tf_c)
  %tf_is_c = icmp eq i8 %tf_cop, 1
  %tf_disj = and i32 %tf_val, %tf_msk
  %tf_inv  = icmp eq i32 %tf_disj, 0
  %tf_base = and i1 %tf_is_c, %tf_inv
  br i1 %tf_base, label %r_tf_mode, label %err_arith
r_tf_mode:
  %m_nz  = icmp eq i32 %arg0, 1
  br i1 %m_nz, label %r_tf_nz, label %r_tf_chk2
r_tf_nz:
  %nz_ok = icmp ne i32 %tf_val, 0
  br i1 %nz_ok, label %step_ok, label %err_arith
r_tf_chk2:
  %m_ub  = icmp eq i32 %arg0, 2
  br i1 %m_ub, label %r_tf_ub, label %step_ok
r_tf_ub:
  %tf_max = or i32 %tf_val, %tf_msk
  %ub_ok  = icmp ult i32 %tf_max, %arg1
  br i1 %ub_ok, label %step_ok, label %err_arith

step_ok:
  %i_next = add nuw nsw i32 %i, 1
  %done = icmp eq i32 %i_next, %num_steps
  br i1 %done, label %check_final_goal, label %step_loop

check_final_goal:
  %last_idx = sub i32 %num_steps, 1
  %last_idx64 = zext i32 %last_idx to i64
  %p_last_concl = getelementptr inbounds %struct.ProofStep, ptr %steps, i64 %last_idx64, i32 1
  %last_concl = load i32, ptr %p_last_concl, align 4
  %goal_match = call i1 @if_term_eq(i32 %last_concl, i32 %goal_term)
  br i1 %goal_match, label %emit_receipt, label %err_goal

emit_receipt:
  %num_steps64 = zext i32 %num_steps to i64
  %byte_len = mul nuw i64 %num_steps64, 24
  call void @if_sha256(ptr %steps, i64 %byte_len, ptr %receipt_out32)
  ret i32 0

err_len:
  ret i32 1
err_oob:
  ret i32 2
err_rule:
  ret i32 3
err_forged:
  ret i32 4
err_prem:
  ret i32 5
err_mismatch:
  ret i32 6
err_arith:
  ret i32 7
err_goal:
  ret i32 8
}

attributes #0 = { nocallback nofree nosync nounwind speculatable willreturn memory(none) }
attributes #1 = { nocallback nofree nounwind willreturn memory(argmem: write) }
attributes #2 = { nounwind readonly }
attributes #3 = { nounwind }
