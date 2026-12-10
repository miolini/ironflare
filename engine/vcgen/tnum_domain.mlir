// IronFlare Untrusted Engine: Tristate Known-Bits (tnum) + Interval Reduced-Product Domain (Pure MLIR)
//
// A tnum is a pair (val: i64, mask: i64) with invariant (val & mask) == 0:
//   - mask bit = 0 => bit is KNOWN to equal the corresponding bit of `val`
//   - mask bit = 1 => bit is UNKNOWN (0 or 1)
//
// Implements branchless eBPF/Vishwanathan-Shacham tnum transfer functions and
// interval<->tnum reduced-product tightening in pure MLIR (zero heap, O(1) per op).

module {
  // tnum bitwise AND: known 0 beats unknown; unknown & 1 = unknown.
  func.func @if_tnum_and(%av: i64, %am: i64, %bv: i64, %bm: i64) -> (i64, i64) {
    %alpha = arith.ori %av, %am : i64
    %beta  = arith.ori %bv, %bm : i64
    %v     = arith.andi %av, %bv : i64
    %ab    = arith.andi %alpha, %beta : i64
    %neg_v = arith.constant -1 : i64
    %not_v = arith.xori %v, %neg_v : i64
    %m     = arith.andi %ab, %not_v : i64
    return %v, %m : i64, i64
  }

  // tnum bitwise OR: known 1 beats unknown; unknown | 0 = unknown.
  func.func @if_tnum_or(%av: i64, %am: i64, %bv: i64, %bm: i64) -> (i64, i64) {
    %v     = arith.ori %av, %bv : i64
    %mu    = arith.ori %am, %bm : i64
    %neg1  = arith.constant -1 : i64
    %not_v = arith.xori %v, %neg1 : i64
    %m     = arith.andi %mu, %not_v : i64
    return %v, %m : i64, i64
  }

  // tnum bitwise XOR: unknown xor anything = unknown.
  func.func @if_tnum_xor(%av: i64, %am: i64, %bv: i64, %bm: i64) -> (i64, i64) {
    %mu    = arith.ori %am, %bm : i64
    %vx    = arith.xori %av, %bv : i64
    %neg1  = arith.constant -1 : i64
    %not_m = arith.xori %mu, %neg1 : i64
    %v     = arith.andi %vx, %not_m : i64
    return %v, %mu : i64, i64
  }

  // tnum left shift by known constant %sh (< 64).
  func.func @if_tnum_shl(%av: i64, %am: i64, %sh: i64) -> (i64, i64) {
    %v = arith.shli %av, %sh : i64
    %m = arith.shli %am, %sh : i64
    return %v, %m : i64, i64
  }

  // tnum logical right shift by known constant %sh (< 64).
  func.func @if_tnum_lshr(%av: i64, %am: i64, %sh: i64) -> (i64, i64) {
    %v = arith.shrui %av, %sh : i64
    %m = arith.shrui %am, %sh : i64
    return %v, %m : i64, i64
  }

  // Exact branchless tnum addition (Vishwanathan et al. / Linux kernel eBPF tnum_add).
  func.func @if_tnum_add(%av: i64, %am: i64, %bv: i64, %bm: i64) -> (i64, i64) {
    %sm    = arith.addi %am, %bm : i64
    %sv    = arith.addi %av, %bv : i64
    %sigma = arith.addi %sm, %sv : i64
    %chi   = arith.xori %sigma, %sv : i64
    %m1    = arith.ori %chi, %am : i64
    %mu    = arith.ori %m1, %bm : i64
    %neg1  = arith.constant -1 : i64
    %not_m = arith.xori %mu, %neg1 : i64
    %v     = arith.andi %sv, %not_m : i64
    return %v, %mu : i64, i64
  }

  // Reduced product: tighten unsigned interval [lo, hi] using tnum (v, m).
  // Every concrete x in tnum(v, m) satisfies: v <=u x <=u (v | m).
  // Returns (new_lo, new_hi).
  func.func @if_tnum_tighten_interval(%lo: i64, %hi: i64, %v: i64, %m: i64) -> (i64, i64) {
    %tmax   = arith.ori %v, %m : i64
    %lo_lt  = arith.cmpi ult, %lo, %v : i64
    %new_lo = arith.select %lo_lt, %v, %lo : i64
    %hi_gt  = arith.cmpi ugt, %hi, %tmax : i64
    %new_hi = arith.select %hi_gt, %tmax, %hi : i64
    return %new_lo, %new_hi : i64, i64
  }
}
