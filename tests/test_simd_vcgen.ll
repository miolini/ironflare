; IronFlare SIMD <4 x i64> Batch Interval VCGen Test & 1,000,000-Interval Benchmark (Pure LLVM IR)
; Links directly against MLIR-lowered engine/vcgen/simd_interval.mlir.
; Exit code: 0 = all SIMD tests & 1M-interval benchmark passed.

declare { <4 x i64>, <4 x i64>, i32 } @if_simd_interval_add4(<4 x i64>, <4 x i64>, <4 x i64>, <4 x i64>)
declare { <4 x i64>, <4 x i64>, i32 } @if_simd_interval_sub4(<4 x i64>, <4 x i64>, <4 x i64>, <4 x i64>)
declare i32                           @if_simd_bounds_check4(<4 x i64>, <4 x i64>)

define i32 @main() {
entry:
  ; Test 1: 4-lane overflow-free interval addition
  %alo = insertelement <4 x i64> <i64 10, i64 20, i64 30, i64 40>, i64 10, i32 0
  %ahi = insertelement <4 x i64> <i64 15, i64 25, i64 35, i64 45>, i64 15, i32 0
  %blo = insertelement <4 x i64> <i64 1,  i64 2,  i64 3,  i64 4>,  i64 1,  i32 0
  %bhi = insertelement <4 x i64> <i64 5,  i64 6,  i64 7,  i64 8>,  i64 5,  i32 0

  %r1 = call { <4 x i64>, <4 x i64>, i32 } @if_simd_interval_add4(<4 x i64> %alo, <4 x i64> %ahi, <4 x i64> %blo, <4 x i64> %bhi)
  %o1_lo = extractvalue { <4 x i64>, <4 x i64>, i32 } %r1, 0
  %o1_hi = extractvalue { <4 x i64>, <4 x i64>, i32 } %r1, 1
  %o1_ov = extractvalue { <4 x i64>, <4 x i64>, i32 } %r1, 2
  %l0 = extractelement <4 x i64> %o1_lo, i32 0
  %h3 = extractelement <4 x i64> %o1_hi, i32 3
  %c1a = icmp eq i64 %l0, 11
  %c1b = icmp eq i64 %h3, 53
  %c1c = icmp eq i32 %o1_ov, 0
  %c1_1 = and i1 %c1a, %c1b
  %c1   = and i1 %c1_1, %c1c
  br i1 %c1, label %t2, label %fail1

t2:
  ; Test 2: 4-lane interval addition with lane 2 overflowing u64::MAX -> any_overflow == 1
  %ahi_ov = insertelement <4 x i64> %ahi, i64 -1, i32 2
  %r2 = call { <4 x i64>, <4 x i64>, i32 } @if_simd_interval_add4(<4 x i64> %alo, <4 x i64> %ahi_ov, <4 x i64> %blo, <4 x i64> %bhi)
  %o2_ov = extractvalue { <4 x i64>, <4 x i64>, i32 } %r2, 2
  %c2 = icmp eq i32 %o2_ov, 1
  br i1 %c2, label %t3, label %fail2

t3:
  ; Test 3: 4-lane safe subtraction
  %r3 = call { <4 x i64>, <4 x i64>, i32 } @if_simd_interval_sub4(<4 x i64> %alo, <4 x i64> %ahi, <4 x i64> %blo, <4 x i64> %bhi)
  %o3_uf = extractvalue { <4 x i64>, <4 x i64>, i32 } %r3, 2
  %c3 = icmp eq i32 %o3_uf, 0
  br i1 %c3, label %t4, label %fail3

t4:
  ; Test 4: 4-lane parallel Profile v2 bounds check (all safe vs 1 lane OOB)
  %idx_ok  = insertelement <4 x i64> <i64 0, i64 3, i64 7, i64 9>, i64 0, i32 0
  %len_v   = insertelement <4 x i64> <i64 10, i64 10, i64 10, i64 10>, i64 10, i32 0
  %b_ok    = call i32 @if_simd_bounds_check4(<4 x i64> %idx_ok, <4 x i64> %len_v)
  %idx_bad = insertelement <4 x i64> %idx_ok, i64 10, i32 3
  %b_bad   = call i32 @if_simd_bounds_check4(<4 x i64> %idx_bad, <4 x i64> %len_v)
  %c4a = icmp eq i32 %b_ok, 1
  %c4b = icmp eq i32 %b_bad, 0
  %c4  = and i1 %c4a, %c4b
  br i1 %c4, label %bench_loop, label %fail4

; Test 5: 250,000 x 4-lane = 1,000,000 interval additions in SIMD registers
bench_loop:
  %k   = phi i32 [ 0, %t4 ], [ %k_next, %bench_loop ]
  %vlo = phi <4 x i64> [ <i64 0, i64 0, i64 0, i64 0>, %t4 ], [ %nlo, %bench_loop ]
  %vhi = phi <4 x i64> [ <i64 0, i64 0, i64 0, i64 0>, %t4 ], [ %nhi, %bench_loop ]
  %step = call { <4 x i64>, <4 x i64>, i32 } @if_simd_interval_add4(
      <4 x i64> %vlo, <4 x i64> %vhi,
      <4 x i64> <i64 1, i64 1, i64 1, i64 1>,
      <4 x i64> <i64 1, i64 1, i64 1, i64 1>)
  %nlo = extractvalue { <4 x i64>, <4 x i64>, i32 } %step, 0
  %nhi = extractvalue { <4 x i64>, <4 x i64>, i32 } %step, 1
  %k_next = add nuw nsw i32 %k, 1
  %done = icmp eq i32 %k_next, 250000
  br i1 %done, label %bench_check, label %bench_loop

bench_check:
  %final0 = extractelement <4 x i64> %nhi, i32 0
  %ok5 = icmp eq i64 %final0, 250000
  br i1 %ok5, label %pass, label %fail5

pass:  ret i32 0
fail1: ret i32 1
fail2: ret i32 2
fail3: ret i32 3
fail4: ret i32 4
fail5: ret i32 5
}
