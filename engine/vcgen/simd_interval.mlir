// IronFlare Untrusted Engine: SIMD Vectorized <4 x i64> Batch Interval VCGen (Pure MLIR)
//
// Processes 4 independent 64-bit interval bounds or Profile v2 slice bounds checks
// in parallel using MLIR `vector` dialect lowered to native NEON / AVX2 SIMD instructions.
// Zero branches, zero heap allocation.

module {
  // 4-lane parallel unsigned interval addition: [a_lo, a_hi] + [b_lo, b_hi].
  // Returns (out_lo: vector<4xi64>, out_hi: vector<4xi64>, any_overflow: i32).
  func.func @if_simd_interval_add4(
      %a_lo: vector<4xi64>, %a_hi: vector<4xi64>,
      %b_lo: vector<4xi64>, %b_hi: vector<4xi64>) -> (vector<4xi64>, vector<4xi64>, i32) {
    %vzero = arith.constant dense<0> : vector<4xi64>
    %vmax  = arith.constant dense<-1> : vector<4xi64>

    %lo_sum = arith.addi %a_lo, %b_lo : vector<4xi64>
    %hi_sum = arith.addi %a_hi, %b_hi : vector<4xi64>

    // Lane k overflows iff hi_sum[k] <u a_hi[k] (unsigned 64-bit wrap)
    %ov_vec = arith.cmpi ult, %hi_sum, %a_hi : vector<4xi64>

    %out_lo = arith.select %ov_vec, %vzero, %lo_sum : vector<4xi1>, vector<4xi64>
    %out_hi = arith.select %ov_vec, %vmax,  %hi_sum : vector<4xi1>, vector<4xi64>

    %any_ov1 = vector.reduction <or>, %ov_vec : vector<4xi1> into i1
    %any_ov  = arith.extui %any_ov1 : i1 to i32
    return %out_lo, %out_hi, %any_ov : vector<4xi64>, vector<4xi64>, i32
  }

  // 4-lane parallel unsigned interval subtraction: [a_lo, a_hi] - [b_lo, b_hi].
  // Returns (out_lo: vector<4xi64>, out_hi: vector<4xi64>, any_underflow: i32).
  func.func @if_simd_interval_sub4(
      %a_lo: vector<4xi64>, %a_hi: vector<4xi64>,
      %b_lo: vector<4xi64>, %b_hi: vector<4xi64>) -> (vector<4xi64>, vector<4xi64>, i32) {
    %vzero = arith.constant dense<0> : vector<4xi64>
    %vmax  = arith.constant dense<-1> : vector<4xi64>

    %uf_vec = arith.cmpi ult, %a_lo, %b_hi : vector<4xi64>
    %lo_dif = arith.subi %a_lo, %b_hi : vector<4xi64>
    %hi_dif = arith.subi %a_hi, %b_lo : vector<4xi64>

    %out_lo = arith.select %uf_vec, %vzero, %lo_dif : vector<4xi1>, vector<4xi64>
    %out_hi = arith.select %uf_vec, %vmax,  %hi_dif : vector<4xi1>, vector<4xi64>

    %any_uf1 = vector.reduction <or>, %uf_vec : vector<4xi1> into i1
    %any_uf  = arith.extui %any_uf1 : i1 to i32
    return %out_lo, %out_hi, %any_uf : vector<4xi64>, vector<4xi64>, i32
  }

  // 4-lane parallel Profile v2 slice/array bounds check:
  // Returns 1 iff ALL 4 lanes satisfy idx_hi[k] <u len_lo[k], else 0.
  func.func @if_simd_bounds_check4(
      %idx_hi: vector<4xi64>, %len_lo: vector<4xi64>) -> i32 {
    %in_bounds = arith.cmpi ult, %idx_hi, %len_lo : vector<4xi64>
    %all_ok1   = vector.reduction <and>, %in_bounds : vector<4xi1> into i1
    %all_ok    = arith.extui %all_ok1 : i1 to i32
    return %all_ok : i32
  }
}
