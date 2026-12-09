// IronFlare Untrusted Engine: Signed Two's-Complement Interval Domain (Pure MLIR)
//
// Computes sound signed interval bounds [out_lo, out_hi] and overflow / INT_MIN / -1
// UB flags across Rust signed integer widths (i8, i16, i32, i64, isize).
// Zero heap allocation; lowers directly to native LLVM IR register instructions.

module {
  // Compute signed (min_s, max_s) for bitwidth in {8, 16, 32, 64}.
  func.func private @signed_bounds(%bits: i32) -> (i64, i64) {
    %c8  = arith.constant 8 : i32
    %c16 = arith.constant 16 : i32
    %c32 = arith.constant 32 : i32

    %min8  = arith.constant -128 : i64
    %max8  = arith.constant 127 : i64
    %min16 = arith.constant -32768 : i64
    %max16 = arith.constant 32767 : i64
    %min32 = arith.constant -2147483648 : i64
    %max32 = arith.constant 2147483647 : i64
    %min64 = arith.constant -9223372036854775808 : i64
    %max64 = arith.constant 9223372036854775807 : i64

    %is8  = arith.cmpi eq, %bits, %c8 : i32
    %is16 = arith.cmpi eq, %bits, %c16 : i32
    %is32 = arith.cmpi eq, %bits, %c32 : i32

    %mn0 = arith.select %is32, %min32, %min64 : i64
    %mn1 = arith.select %is16, %min16, %mn0 : i64
    %mn2 = arith.select %is8,  %min8,  %mn1 : i64

    %mx0 = arith.select %is32, %max32, %max64 : i64
    %mx1 = arith.select %is16, %max16, %mx0 : i64
    %mx2 = arith.select %is8,  %max8,  %mx1 : i64
    return %mn2, %mx2 : i64, i64
  }

  // Exact 64-bit signed add with overflow detection: returns (sum, overflowed: i1).
  func.func private @sadd_ov(%a: i64, %b: i64) -> (i64, i1) {
    %z64 = arith.constant 0 : i64
    %sum = arith.addi %a, %b : i64
    %x1  = arith.xori %a, %b : i64
    %x2  = arith.xori %a, %sum : i64
    %same = arith.cmpi sge, %x1, %z64 : i64
    %diff = arith.cmpi slt, %x2, %z64 : i64
    %ov   = arith.andi %same, %diff : i1
    return %sum, %ov : i64, i1
  }

  // Exact 64-bit signed sub with overflow detection: returns (diff, overflowed: i1).
  func.func private @ssub_ov(%a: i64, %b: i64) -> (i64, i1) {
    %z64 = arith.constant 0 : i64
    %dif = arith.subi %a, %b : i64
    %x1  = arith.xori %a, %b : i64
    %x2  = arith.xori %a, %dif : i64
    %din  = arith.cmpi slt, %x1, %z64 : i64
    %dout = arith.cmpi slt, %x2, %z64 : i64
    %ov   = arith.andi %din, %dout : i1
    return %dif, %ov : i64, i1
  }

  // Signed interval addition: [a_lo, a_hi] + [b_lo, b_hi] within width %bits.
  // Returns (out_lo, out_hi, may_overflow: i32).
  func.func @if_vcgen_sinterval_add(
      %a_lo: i64, %a_hi: i64,
      %b_lo: i64, %b_hi: i64,
      %bits: i32) -> (i64, i64, i32) {
    %min_s, %max_s = func.call @signed_bounds(%bits) : (i32) -> (i64, i64)
    %c0 = arith.constant 0 : i32
    %c1 = arith.constant 1 : i32

    %lo_s, %lo_ov64 = func.call @sadd_ov(%a_lo, %b_lo) : (i64, i64) -> (i64, i1)
    %hi_s, %hi_ov64 = func.call @sadd_ov(%a_hi, %b_hi) : (i64, i64) -> (i64, i1)

    %lo_oob = arith.cmpi slt, %lo_s, %min_s : i64
    %hi_oob = arith.cmpi sgt, %hi_s, %max_s : i64
    %o1 = arith.ori %lo_ov64, %hi_ov64 : i1
    %o2 = arith.ori %lo_oob, %hi_oob : i1
    %ov = arith.ori %o1, %o2 : i1

    %out_lo = arith.select %ov, %min_s, %lo_s : i64
    %out_hi = arith.select %ov, %max_s, %hi_s : i64
    %ov32   = arith.select %ov, %c1, %c0 : i32
    return %out_lo, %out_hi, %ov32 : i64, i64, i32
  }

  // Signed interval subtraction: [a_lo, a_hi] - [b_lo, b_hi] within width %bits.
  // Min result is a_lo - b_hi; max result is a_hi - b_lo.
  // Returns (out_lo, out_hi, may_overflow: i32).
  func.func @if_vcgen_sinterval_sub(
      %a_lo: i64, %a_hi: i64,
      %b_lo: i64, %b_hi: i64,
      %bits: i32) -> (i64, i64, i32) {
    %min_s, %max_s = func.call @signed_bounds(%bits) : (i32) -> (i64, i64)
    %c0 = arith.constant 0 : i32
    %c1 = arith.constant 1 : i32

    %lo_d, %lo_ov64 = func.call @ssub_ov(%a_lo, %b_hi) : (i64, i64) -> (i64, i1)
    %hi_d, %hi_ov64 = func.call @ssub_ov(%a_hi, %b_lo) : (i64, i64) -> (i64, i1)

    %lo_oob = arith.cmpi slt, %lo_d, %min_s : i64
    %hi_oob = arith.cmpi sgt, %hi_d, %max_s : i64
    %o1 = arith.ori %lo_ov64, %hi_ov64 : i1
    %o2 = arith.ori %lo_oob, %hi_oob : i1
    %ov = arith.ori %o1, %o2 : i1

    %out_lo = arith.select %ov, %min_s, %lo_d : i64
    %out_hi = arith.select %ov, %max_s, %hi_d : i64
    %ov32   = arith.select %ov, %c1, %c0 : i32
    return %out_lo, %out_hi, %ov32 : i64, i64, i32
  }

  // Signed interval division: [a_lo, a_hi] / [b_lo, b_hi] within width %bits.
  // Detects BOTH div-by-zero (0 in [b_lo, b_hi]) AND signed INT_MIN / -1 overflow!
  // Returns (out_lo, out_hi, may_fault: i32).
  func.func @if_vcgen_sinterval_sdiv(
      %a_lo: i64, %a_hi: i64,
      %b_lo: i64, %b_hi: i64,
      %bits: i32) -> (i64, i64, i32) {
    %min_s, %max_s = func.call @signed_bounds(%bits) : (i32) -> (i64, i64)
    %z64  = arith.constant 0 : i64
    %neg1 = arith.constant -1 : i64
    %c0   = arith.constant 0 : i32
    %c1   = arith.constant 1 : i32

    // 1. Check if 0 in [b_lo, b_hi]
    %b_le0 = arith.cmpi sle, %b_lo, %z64 : i64
    %b_ge0 = arith.cmpi sge, %b_hi, %z64 : i64
    %has_zero = arith.andi %b_le0, %b_ge0 : i1

    // 2. Check if INT_MIN (width-specific or i64::MIN) in [a_lo, a_hi] AND -1 in [b_lo, b_hi]
    %min64 = arith.constant -9223372036854775808 : i64
    %a_le_min = arith.cmpi sle, %a_lo, %min_s : i64
    %a_ge_min = arith.cmpi sge, %a_hi, %min_s : i64
    %in_min_s = arith.andi %a_le_min, %a_ge_min : i1
    %is_min64 = arith.cmpi eq, %a_lo, %min64 : i64
    %has_min  = arith.ori %in_min_s, %is_min64 : i1
    %b_lem1  = arith.cmpi sle, %b_lo, %neg1 : i64
    %b_gem1  = arith.cmpi sge, %b_hi, %neg1 : i64
    %has_m1  = arith.andi %b_lem1, %b_gem1 : i1
    %min_ov  = arith.andi %has_min, %has_m1 : i1

    %bad = arith.ori %has_zero, %min_ov : i1
    cf.cond_br %bad, ^bb_bad, ^bb_ok

  ^bb_bad:
    return %min_s, %max_s, %c1 : i64, i64, i32

  ^bb_ok:
    // Evaluate all 4 corners and take min/max (exact for non-zero divisor interval)
    %q0 = arith.divsi %a_lo, %b_lo : i64
    %q1 = arith.divsi %a_lo, %b_hi : i64
    %q2 = arith.divsi %a_hi, %b_lo : i64
    %q3 = arith.divsi %a_hi, %b_hi : i64

    %mn01 = arith.minsi %q0, %q1 : i64
    %mn23 = arith.minsi %q2, %q3 : i64
    %out_lo = arith.minsi %mn01, %mn23 : i64

    %mx01 = arith.maxsi %q0, %q1 : i64
    %mx23 = arith.maxsi %q2, %q3 : i64
    %out_hi = arith.maxsi %mx01, %mx23 : i64
    return %out_lo, %out_hi, %c0 : i64, i64, i32
  }
}
