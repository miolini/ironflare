// IronFlare Ring-0 Semantics: Canonical Rust MIR Profile v1 (Scalars & UB) in Pure MLIR
//
// Fault codes:
//   0   = FAULT_NONE
//   1   = FAULT_PANIC
//   2   = FAULT_UB_OVERFLOW
//   3   = FAULT_UB_DIV_ZERO
//   4   = FAULT_UB_DIV_OVERFLOW
//   5   = FAULT_UB_DIV_INEXACT
//   6   = FAULT_UB_SHIFT
//   255 = FAULT_UNSUPPORTED (fail-closed)

module {
  // Compute bitmask for width in {8, 16, 32, 64}. Returns 0 if unsupported width.
  func.func private @width_mask(%bits: i32) -> i64 {
    %c8  = arith.constant 8 : i32
    %c16 = arith.constant 16 : i32
    %c32 = arith.constant 32 : i32
    %c64 = arith.constant 64 : i32
    %m8  = arith.constant 255 : i64
    %m16 = arith.constant 65535 : i64
    %m32 = arith.constant 4294967295 : i64
    %m64 = arith.constant -1 : i64
    %z   = arith.constant 0 : i64

    %is8  = arith.cmpi eq, %bits, %c8 : i32
    %is16 = arith.cmpi eq, %bits, %c16 : i32
    %is32 = arith.cmpi eq, %bits, %c32 : i32
    %is64 = arith.cmpi eq, %bits, %c64 : i32

    %r0 = arith.select %is64, %m64, %z : i64
    %r1 = arith.select %is32, %m32, %r0 : i64
    %r2 = arith.select %is16, %m16, %r1 : i64
    %r3 = arith.select %is8,  %m8,  %r2 : i64
    return %r3 : i64
  }

  // Sign-extend low %bits of %v to i64.
  func.func private @sext_width(%v: i64, %bits: i32) -> i64 {
    %c64 = arith.constant 64 : i32
    %sh32 = arith.subi %c64, %bits : i32
    %sh = arith.extui %sh32 : i32 to i64
    %l = arith.shli %v, %sh : i64
    %r = arith.shrsi %l, %sh : i64
    return %r : i64
  }

  // Canonical Ring-0 Profile v1 binary operation evaluator.
  // Returns (result_value_masked_to_bits, fault_code).
  func.func @if_mir_v1_eval_binop(
      %op: i32,
      %lhs_raw: i64,
      %rhs_raw: i64,
      %bits: i32,
      %is_signed: i32,
      %overflow_checks: i32) -> (i64, i32) {
    %z64 = arith.constant 0 : i64
    %c0  = arith.constant 0 : i32
    %c1  = arith.constant 1 : i32
    %c2  = arith.constant 2 : i32
    %c3  = arith.constant 3 : i32
    %c4  = arith.constant 4 : i32
    %c5  = arith.constant 5 : i32
    %c6  = arith.constant 6 : i32
    %c255 = arith.constant 255 : i32

    %mask = func.call @width_mask(%bits) : (i32) -> i64
    %bad_w = arith.cmpi eq, %mask, %z64 : i64
    cf.cond_br %bad_w, ^bb_unsup, ^bb_valid_w

  ^bb_valid_w:
    %lhs_u = arith.andi %lhs_raw, %mask : i64
    %rhs_u = arith.andi %rhs_raw, %mask : i64
    %signed_b = arith.cmpi ne, %is_signed, %c0 : i32
    %chk_b    = arith.cmpi ne, %overflow_checks, %c0 : i32

    // Dispatch by canonical opcode
    %op1  = arith.constant 1 : i32
    %op2  = arith.constant 2 : i32
    %op3  = arith.constant 3 : i32
    %op4  = arith.constant 4 : i32
    %op5  = arith.constant 5 : i32
    %op6  = arith.constant 6 : i32
    %op7  = arith.constant 7 : i32
    %op8  = arith.constant 8 : i32
    %op9  = arith.constant 9 : i32
    %op10 = arith.constant 10 : i32
    %op11 = arith.constant 11 : i32
    %op12 = arith.constant 12 : i32
    %op13 = arith.constant 13 : i32
    %op14 = arith.constant 14 : i32
    %op15 = arith.constant 15 : i32
    %op16 = arith.constant 16 : i32
    %op17 = arith.constant 17 : i32
    %op18 = arith.constant 18 : i32
    %op19 = arith.constant 19 : i32
    %op20 = arith.constant 20 : i32
    %op21 = arith.constant 21 : i32
    %op22 = arith.constant 22 : i32
    %op23 = arith.constant 23 : i32

    %is_add = arith.cmpi eq, %op, %op1 : i32
    cf.cond_br %is_add, ^bb_add(%chk_b, %c1 : i1, i32), ^bb_chk2

  ^bb_chk2:
    %is_sub = arith.cmpi eq, %op, %op2 : i32
    cf.cond_br %is_sub, ^bb_sub(%chk_b, %c1 : i1, i32), ^bb_chk3

  ^bb_chk3:
    %is_mul = arith.cmpi eq, %op, %op3 : i32
    cf.cond_br %is_mul, ^bb_mul(%chk_b, %c1 : i1, i32), ^bb_chk4

  ^bb_chk4:
    %is_div = arith.cmpi eq, %op, %op4 : i32
    cf.cond_br %is_div, ^bb_div, ^bb_chk5

  ^bb_chk5:
    %is_rem = arith.cmpi eq, %op, %op5 : i32
    cf.cond_br %is_rem, ^bb_rem, ^bb_chk6

  ^bb_chk6:
    %is_uadd = arith.cmpi eq, %op, %op6 : i32
    %true_v = arith.constant true
    cf.cond_br %is_uadd, ^bb_add(%true_v, %c2 : i1, i32), ^bb_chk7

  ^bb_chk7:
    %is_usub = arith.cmpi eq, %op, %op7 : i32
    cf.cond_br %is_usub, ^bb_sub(%true_v, %c2 : i1, i32), ^bb_chk8

  ^bb_chk8:
    %is_umul = arith.cmpi eq, %op, %op8 : i32
    cf.cond_br %is_umul, ^bb_mul(%true_v, %c2 : i1, i32), ^bb_chk9

  ^bb_chk9:
    %is_udiv_exact = arith.cmpi eq, %op, %op9 : i32
    cf.cond_br %is_udiv_exact, ^bb_div_exact, ^bb_chk10

  ^bb_chk10:
    %is_shl = arith.cmpi eq, %op, %op10 : i32
    cf.cond_br %is_shl, ^bb_shl, ^bb_chk11

  ^bb_chk11:
    %is_shr = arith.cmpi eq, %op, %op11 : i32
    cf.cond_br %is_shr, ^bb_shr, ^bb_chk12

  ^bb_chk12:
    %is_band = arith.cmpi eq, %op, %op12 : i32
    cf.cond_br %is_band, ^bb_band, ^bb_chk13

  ^bb_chk13:
    %is_bor = arith.cmpi eq, %op, %op13 : i32
    cf.cond_br %is_bor, ^bb_bor, ^bb_chk14

  ^bb_chk14:
    %is_bxor = arith.cmpi eq, %op, %op14 : i32
    cf.cond_br %is_bxor, ^bb_bxor, ^bb_chk15

  ^bb_chk15:
    %is_wadd = arith.cmpi eq, %op, %op15 : i32
    %false_v = arith.constant false
    cf.cond_br %is_wadd, ^bb_add(%false_v, %c0 : i1, i32), ^bb_chk16

  ^bb_chk16:
    %is_wsub = arith.cmpi eq, %op, %op16 : i32
    cf.cond_br %is_wsub, ^bb_sub(%false_v, %c0 : i1, i32), ^bb_chk17

  ^bb_chk17:
    %is_wmul = arith.cmpi eq, %op, %op17 : i32
    cf.cond_br %is_wmul, ^bb_mul(%false_v, %c0 : i1, i32), ^bb_chk_cmp

  ^bb_chk_cmp:
    %is_eq = arith.cmpi eq, %op, %op18 : i32
    %is_ne = arith.cmpi eq, %op, %op19 : i32
    %is_lt = arith.cmpi eq, %op, %op20 : i32
    %is_le = arith.cmpi eq, %op, %op21 : i32
    %is_gt = arith.cmpi eq, %op, %op22 : i32
    %is_ge = arith.cmpi eq, %op, %op23 : i32
    %any1 = arith.ori %is_eq, %is_ne : i1
    %any2 = arith.ori %is_lt, %is_le : i1
    %any3 = arith.ori %is_gt, %is_ge : i1
    %any12 = arith.ori %any1, %any2 : i1
    %any_cmp = arith.ori %any12, %any3 : i1
    cf.cond_br %any_cmp, ^bb_cmp, ^bb_unsup

  // ADD (checked / unchecked / wrapping)
  ^bb_add(%do_chk_a: i1, %ov_fault_a: i32):
    %sum_raw = arith.addi %lhs_u, %rhs_u : i64
    %sum_m   = arith.andi %sum_raw, %mask : i64
    cf.cond_br %do_chk_a, ^bb_add_chk(%sum_m, %ov_fault_a : i64, i32), ^bb_ok(%sum_m : i64)

  ^bb_add_chk(%sum_c: i64, %afault: i32):
    cf.cond_br %signed_b, ^bb_add_schk(%sum_c, %afault : i64, i32), ^bb_add_uchk(%sum_c, %afault : i64, i32)

  ^bb_add_uchk(%sum_u: i64, %aufault: i32):
    // Unsigned add overflows iff (sum_u <u lhs_u)
    %u_ov = arith.cmpi ult, %sum_u, %lhs_u : i64
    %rf_u = arith.select %u_ov, %aufault, %c0 : i32
    %rv_u = arith.select %u_ov, %z64, %sum_u : i64
    return %rv_u, %rf_u : i64, i32

  ^bb_add_schk(%sum_s: i64, %asfault: i32):
    // Signed add overflows iff sign(lhs) == sign(rhs) && sign(sum) != sign(lhs)
    %ls = func.call @sext_width(%lhs_u, %bits) : (i64, i32) -> i64
    %rs = func.call @sext_width(%rhs_u, %bits) : (i64, i32) -> i64
    %ss = func.call @sext_width(%sum_s, %bits) : (i64, i32) -> i64
    %x1 = arith.xori %ls, %rs : i64
    %x2 = arith.xori %ls, %ss : i64
    %same_sign = arith.cmpi sge, %x1, %z64 : i64
    %diff_res  = arith.cmpi slt, %x2, %z64 : i64
    %s_ov = arith.andi %same_sign, %diff_res : i1
    %rf_s = arith.select %s_ov, %asfault, %c0 : i32
    %rv_s = arith.select %s_ov, %z64, %sum_s : i64
    return %rv_s, %rf_s : i64, i32

  // SUB (checked / unchecked / wrapping)
  ^bb_sub(%do_chk_s: i1, %ov_fault_s: i32):
    %dif_raw = arith.subi %lhs_u, %rhs_u : i64
    %dif_m   = arith.andi %dif_raw, %mask : i64
    cf.cond_br %do_chk_s, ^bb_sub_chk(%dif_m, %ov_fault_s : i64, i32), ^bb_ok(%dif_m : i64)

  ^bb_sub_chk(%dif_c: i64, %sfault: i32):
    cf.cond_br %signed_b, ^bb_sub_schk(%dif_c, %sfault : i64, i32), ^bb_sub_uchk(%dif_c, %sfault : i64, i32)

  ^bb_sub_uchk(%dif_u: i64, %sufault: i32):
    %us_ov = arith.cmpi ult, %lhs_u, %rhs_u : i64
    %rf_su = arith.select %us_ov, %sufault, %c0 : i32
    %rv_su = arith.select %us_ov, %z64, %dif_u : i64
    return %rv_su, %rf_su : i64, i32

  ^bb_sub_schk(%dif_s: i64, %ssfault: i32):
    %ls2 = func.call @sext_width(%lhs_u, %bits) : (i64, i32) -> i64
    %rs2 = func.call @sext_width(%rhs_u, %bits) : (i64, i32) -> i64
    %ds2 = func.call @sext_width(%dif_s, %bits) : (i64, i32) -> i64
    %sx1 = arith.xori %ls2, %rs2 : i64
    %sx2 = arith.xori %ls2, %ds2 : i64
    %diff_in = arith.cmpi slt, %sx1, %z64 : i64
    %diff_out = arith.cmpi slt, %sx2, %z64 : i64
    %ss_ov = arith.andi %diff_in, %diff_out : i1
    %rf_ss = arith.select %ss_ov, %ssfault, %c0 : i32
    %rv_ss = arith.select %ss_ov, %z64, %dif_s : i64
    return %rv_ss, %rf_ss : i64, i32

  // MUL (checked / unchecked / wrapping)
  ^bb_mul(%do_chk_m: i1, %ov_fault_m: i32):
    %prd_raw = arith.muli %lhs_u, %rhs_u : i64
    %prd_m   = arith.andi %prd_raw, %mask : i64
    cf.cond_br %do_chk_m, ^bb_mul_chk(%prd_m, %ov_fault_m : i64, i32), ^bb_ok(%prd_m : i64)

  ^bb_mul_chk(%prd_c: i64, %mfault: i32):
    cf.cond_br %signed_b, ^bb_mul_schk(%prd_c, %mfault : i64, i32), ^bb_mul_uchk(%prd_c, %mfault : i64, i32)

  ^bb_mul_uchk(%prd_u: i64, %mufault: i32):
    %lo_u, %hi_u = arith.mului_extended %lhs_u, %rhs_u : i64
    %hi_nz = arith.cmpi ne, %hi_u, %z64 : i64
    %lo_trunc = arith.cmpi ne, %lo_u, %prd_u : i64
    %mu_ov = arith.ori %hi_nz, %lo_trunc : i1
    %rf_mu = arith.select %mu_ov, %mufault, %c0 : i32
    %rv_mu = arith.select %mu_ov, %z64, %prd_u : i64
    return %rv_mu, %rf_mu : i64, i32

  ^bb_mul_schk(%prd_s: i64, %msfault: i32):
    %ls3 = func.call @sext_width(%lhs_u, %bits) : (i64, i32) -> i64
    %rs3 = func.call @sext_width(%rhs_u, %bits) : (i64, i32) -> i64
    %lo_s, %hi_s = arith.mulsi_extended %ls3, %rs3 : i64
    %ps3 = func.call @sext_width(%prd_s, %bits) : (i64, i32) -> i64
    %c63 = arith.constant 63 : i64
    %exp_hi = arith.shrsi %ps3, %c63 : i64
    %hi_bad = arith.cmpi ne, %hi_s, %exp_hi : i64
    %lo_bad = arith.cmpi ne, %lo_s, %ps3 : i64
    %ms_ov = arith.ori %hi_bad, %lo_bad : i1
    %rf_ms = arith.select %ms_ov, %msfault, %c0 : i32
    %rv_ms = arith.select %ms_ov, %z64, %prd_s : i64
    return %rv_ms, %rf_ms : i64, i32

  // DIV
  ^bb_div:
    %dz = arith.cmpi eq, %rhs_u, %z64 : i64
    cf.cond_br %dz, ^bb_fault(%c3 : i32), ^bb_div_nz

  ^bb_div_nz:
    cf.cond_br %signed_b, ^bb_sdiv, ^bb_udiv

  ^bb_udiv:
    %uq = arith.divui %lhs_u, %rhs_u : i64
    %uq_m = arith.andi %uq, %mask : i64
    return %uq_m, %c0 : i64, i32

  ^bb_sdiv:
    %ls4 = func.call @sext_width(%lhs_u, %bits) : (i64, i32) -> i64
    %rs4 = func.call @sext_width(%rhs_u, %bits) : (i64, i32) -> i64
    %bm1 = arith.subi %bits, %c1 : i32
    %bm1_64 = arith.extui %bm1 : i32 to i64
    %one64 = arith.constant 1 : i64
    %min_raw = arith.shli %one64, %bm1_64 : i64
    %min_val = func.call @sext_width(%min_raw, %bits) : (i64, i32) -> i64
    %neg1 = arith.constant -1 : i64
    %is_min = arith.cmpi eq, %ls4, %min_val : i64
    %is_m1  = arith.cmpi eq, %rs4, %neg1 : i64
    %div_ov = arith.andi %is_min, %is_m1 : i1
    cf.cond_br %div_ov, ^bb_fault(%c4 : i32), ^bb_sdiv_ok(%ls4, %rs4 : i64, i64)

  ^bb_sdiv_ok(%ls4_ok: i64, %rs4_ok: i64):
    %sq = arith.divsi %ls4_ok, %rs4_ok : i64
    %sq_m = arith.andi %sq, %mask : i64
    return %sq_m, %c0 : i64, i32

  // REM
  ^bb_rem:
    %rz = arith.cmpi eq, %rhs_u, %z64 : i64
    cf.cond_br %rz, ^bb_fault(%c3 : i32), ^bb_rem_nz

  ^bb_rem_nz:
    cf.cond_br %signed_b, ^bb_srem, ^bb_urem

  ^bb_urem:
    %ur = arith.remui %lhs_u, %rhs_u : i64
    %ur_m = arith.andi %ur, %mask : i64
    return %ur_m, %c0 : i64, i32

  ^bb_srem:
    %ls5 = func.call @sext_width(%lhs_u, %bits) : (i64, i32) -> i64
    %rs5 = func.call @sext_width(%rhs_u, %bits) : (i64, i32) -> i64
    %bm1_r = arith.subi %bits, %c1 : i32
    %bm1_r64 = arith.extui %bm1_r : i32 to i64
    %one64_r = arith.constant 1 : i64
    %min_raw_r = arith.shli %one64_r, %bm1_r64 : i64
    %min_val_r = func.call @sext_width(%min_raw_r, %bits) : (i64, i32) -> i64
    %neg1_r = arith.constant -1 : i64
    %is_min_r = arith.cmpi eq, %ls5, %min_val_r : i64
    %is_m1_r  = arith.cmpi eq, %rs5, %neg1_r : i64
    %rem_ov = arith.andi %is_min_r, %is_m1_r : i1
    cf.cond_br %rem_ov, ^bb_fault(%c4 : i32), ^bb_srem_ok(%ls5, %rs5 : i64, i64)

  ^bb_srem_ok(%ls5_ok: i64, %rs5_ok: i64):
    %sr = arith.remsi %ls5_ok, %rs5_ok : i64
    %sr_m = arith.andi %sr, %mask : i64
    return %sr_m, %c0 : i64, i32

  // UNCHECKED_DIV_EXACT (Anneal's flagship UB contract)
  ^bb_div_exact:
    %dez = arith.cmpi eq, %rhs_u, %z64 : i64
    cf.cond_br %dez, ^bb_fault(%c3 : i32), ^bb_div_exact_nz

  ^bb_div_exact_nz:
    %de_rem = arith.remui %lhs_u, %rhs_u : i64
    %inexact = arith.cmpi ne, %de_rem, %z64 : i64
    cf.cond_br %inexact, ^bb_fault(%c5 : i32), ^bb_div_exact_ok

  ^bb_div_exact_ok:
    %de_q = arith.divui %lhs_u, %rhs_u : i64
    %de_qm = arith.andi %de_q, %mask : i64
    return %de_qm, %c0 : i64, i32

  // UNCHECKED_SHL / UNCHECKED_SHR
  ^bb_shl:
    %bits64 = arith.extui %bits : i32 to i64
    %bad_shl = arith.cmpi uge, %rhs_raw, %bits64 : i64
    cf.cond_br %bad_shl, ^bb_fault(%c6 : i32), ^bb_shl_ok

  ^bb_shl_ok:
    %shl_v = arith.shli %lhs_u, %rhs_raw : i64
    %shl_m = arith.andi %shl_v, %mask : i64
    return %shl_m, %c0 : i64, i32

  ^bb_shr:
    %bits64_r = arith.extui %bits : i32 to i64
    %bad_shr = arith.cmpi uge, %rhs_raw, %bits64_r : i64
    cf.cond_br %bad_shr, ^bb_fault(%c6 : i32), ^bb_shr_ok

  ^bb_shr_ok:
    cf.cond_br %signed_b, ^bb_ashr, ^bb_lshr

  ^bb_lshr:
    %lshr_v = arith.shrui %lhs_u, %rhs_raw : i64
    %lshr_m = arith.andi %lshr_v, %mask : i64
    return %lshr_m, %c0 : i64, i32

  ^bb_ashr:
    %ls6 = func.call @sext_width(%lhs_u, %bits) : (i64, i32) -> i64
    %ashr_v = arith.shrsi %ls6, %rhs_raw : i64
    %ashr_m = arith.andi %ashr_v, %mask : i64
    return %ashr_m, %c0 : i64, i32

  // BITWISE
  ^bb_band:
    %ba = arith.andi %lhs_u, %rhs_u : i64
    return %ba, %c0 : i64, i32

  ^bb_bor:
    %bo = arith.ori %lhs_u, %rhs_u : i64
    return %bo, %c0 : i64, i32

  ^bb_bxor:
    %bx = arith.xori %lhs_u, %rhs_u : i64
    return %bx, %c0 : i64, i32

  // COMPARISONS
  ^bb_cmp:
    %ls7 = func.call @sext_width(%lhs_u, %bits) : (i64, i32) -> i64
    %rs7 = func.call @sext_width(%rhs_u, %bits) : (i64, i32) -> i64
    %c_eq = arith.cmpi eq,  %lhs_u, %rhs_u : i64
    %c_ne = arith.cmpi ne,  %lhs_u, %rhs_u : i64
    %ult  = arith.cmpi ult, %lhs_u, %rhs_u : i64
    %ule  = arith.cmpi ule, %lhs_u, %rhs_u : i64
    %ugt  = arith.cmpi ugt, %lhs_u, %rhs_u : i64
    %uge  = arith.cmpi uge, %lhs_u, %rhs_u : i64
    %slt  = arith.cmpi slt, %ls7, %rs7 : i64
    %sle  = arith.cmpi sle, %ls7, %rs7 : i64
    %sgt  = arith.cmpi sgt, %ls7, %rs7 : i64
    %sge  = arith.cmpi sge, %ls7, %rs7 : i64

    %r_lt = arith.select %signed_b, %slt, %ult : i1
    %r_le = arith.select %signed_b, %sle, %ule : i1
    %r_gt = arith.select %signed_b, %sgt, %ugt : i1
    %r_ge = arith.select %signed_b, %sge, %uge : i1

    %f_b = arith.constant false
    %b0 = arith.select %is_ge, %r_ge, %f_b : i1
    %b1 = arith.select %is_gt, %r_gt, %b0 : i1
    %b2 = arith.select %is_le, %r_le, %b1 : i1
    %b3 = arith.select %is_lt, %r_lt, %b2 : i1
    %b4 = arith.select %is_ne, %c_ne, %b3 : i1
    %b5 = arith.select %is_eq, %c_eq, %b4 : i1
    %b64 = arith.extui %b5 : i1 to i64
    return %b64, %c0 : i64, i32

  ^bb_ok(%val_ok: i64):
    return %val_ok, %c0 : i64, i32

  ^bb_fault(%fcode: i32):
    return %z64, %fcode : i64, i32

  ^bb_unsup:
    return %z64, %c255 : i64, i32
  }
}
