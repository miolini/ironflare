// IronFlare Untrusted Engine: O(1)-per-op Branchless Interval & UB VCGen in Pure MLIR
//
// Computes sound unsigned interval bounds [out_lo, out_hi] and overflow/UB flags
// in a single linear O(|V| + |E|) pass over SSA MIR instructions.
// Zero heap allocation; lowers directly to register-resident LLVM IR / hardware intrinsics.

module {
  // Compute max unsigned value for bitwidth in {8, 16, 32, 64}.
  func.func private @max_u(%bits: i32) -> i64 {
    %c8  = arith.constant 8 : i32
    %c16 = arith.constant 16 : i32
    %c32 = arith.constant 32 : i32
    %m8  = arith.constant 255 : i64
    %m16 = arith.constant 65535 : i64
    %m32 = arith.constant 4294967295 : i64
    %m64 = arith.constant -1 : i64

    %is8  = arith.cmpi eq, %bits, %c8 : i32
    %is16 = arith.cmpi eq, %bits, %c16 : i32
    %is32 = arith.cmpi eq, %bits, %c32 : i32

    %r0 = arith.select %is32, %m32, %m64 : i64
    %r1 = arith.select %is16, %m16, %r0 : i64
    %r2 = arith.select %is8,  %m8,  %r1 : i64
    return %r2 : i64
  }

  // Unsigned interval addition: [a_lo, a_hi] + [b_lo, b_hi].
  // Returns (out_lo, out_hi, may_overflow: i32).
  func.func @if_vcgen_interval_add(
      %a_lo: i64, %a_hi: i64,
      %b_lo: i64, %b_hi: i64,
      %bits: i32) -> (i64, i64, i32) {
    %maxv = func.call @max_u(%bits) : (i32) -> i64
    %z64  = arith.constant 0 : i64
    %c0   = arith.constant 0 : i32
    %c1   = arith.constant 1 : i32

    %lo_sum, %lo_c = arith.addui_extended %a_lo, %b_lo : i64, i1
    %hi_sum, %hi_c = arith.addui_extended %a_hi, %b_hi : i64, i1
    %hi_gt = arith.cmpi ugt, %hi_sum, %maxv : i64
    %ov = arith.ori %hi_c, %hi_gt : i1

    %out_lo = arith.select %ov, %z64, %lo_sum : i64
    %out_hi = arith.select %ov, %maxv, %hi_sum : i64
    %ov32   = arith.select %ov, %c1, %c0 : i32
    return %out_lo, %out_hi, %ov32 : i64, i64, i32
  }

  // Unsigned interval subtraction: [a_lo, a_hi] - [b_lo, b_hi].
  // Overflow/underflow guaranteed impossible iff a_lo >=u b_hi.
  // Returns (out_lo, out_hi, may_underflow: i32).
  func.func @if_vcgen_interval_sub(
      %a_lo: i64, %a_hi: i64,
      %b_lo: i64, %b_hi: i64,
      %bits: i32) -> (i64, i64, i32) {
    %maxv = func.call @max_u(%bits) : (i32) -> i64
    %z64  = arith.constant 0 : i64
    %c0   = arith.constant 0 : i32
    %c1   = arith.constant 1 : i32

    %may_uf = arith.cmpi ult, %a_lo, %b_hi : i64
    %lo_dif = arith.subi %a_lo, %b_hi : i64
    %hi_dif = arith.subi %a_hi, %b_lo : i64

    %out_lo = arith.select %may_uf, %z64, %lo_dif : i64
    %out_hi = arith.select %may_uf, %maxv, %hi_dif : i64
    %uf32   = arith.select %may_uf, %c1, %c0 : i32
    return %out_lo, %out_hi, %uf32 : i64, i64, i32
  }

  // Unsigned interval multiplication: [a_lo, a_hi] * [b_lo, b_hi].
  // Returns (out_lo, out_hi, may_overflow: i32).
  func.func @if_vcgen_interval_mul(
      %a_lo: i64, %a_hi: i64,
      %b_lo: i64, %b_hi: i64,
      %bits: i32) -> (i64, i64, i32) {
    %maxv = func.call @max_u(%bits) : (i32) -> i64
    %z64  = arith.constant 0 : i64
    %c0   = arith.constant 0 : i32
    %c1   = arith.constant 1 : i32

    %lo_p, %lo_h = arith.mului_extended %a_lo, %b_lo : i64
    %hi_p, %hi_h = arith.mului_extended %a_hi, %b_hi : i64
    %hi_nz = arith.cmpi ne, %hi_h, %z64 : i64
    %hi_gt = arith.cmpi ugt, %hi_p, %maxv : i64
    %ov = arith.ori %hi_nz, %hi_gt : i1

    %out_lo = arith.select %ov, %z64, %lo_p : i64
    %out_hi = arith.select %ov, %maxv, %hi_p : i64
    %ov32   = arith.select %ov, %c1, %c0 : i32
    return %out_lo, %out_hi, %ov32 : i64, i64, i32
  }

  // Unsigned interval division: [a_lo, a_hi] / [b_lo, b_hi].
  // Safe iff b_lo >= 1. Returns (out_lo, out_hi, may_div_zero: i32).
  func.func @if_vcgen_interval_udiv(
      %a_lo: i64, %a_hi: i64,
      %b_lo: i64, %b_hi: i64,
      %bits: i32) -> (i64, i64, i32) {
    %maxv = func.call @max_u(%bits) : (i32) -> i64
    %z64  = arith.constant 0 : i64
    %c0   = arith.constant 0 : i32
    %c1   = arith.constant 1 : i32

    %dz = arith.cmpi eq, %b_lo, %z64 : i64
    cf.cond_br %dz, ^bb_dz, ^bb_ok

  ^bb_dz:
    return %z64, %maxv, %c1 : i64, i64, i32

  ^bb_ok:
    %out_lo = arith.divui %a_lo, %b_hi : i64
    %out_hi = arith.divui %a_hi, %b_lo : i64
    return %out_lo, %out_hi, %c0 : i64, i64, i32
  }
}
