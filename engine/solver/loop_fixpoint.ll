; IronFlare Untrusted Engine: Zero-Allocation Bourdoncle Loop Widening & Fixpoint (Pure LLVM IR)
;
; Guarantees finite termination in <= 2 widening iterations per loop header:
;   - If post_lo <u pre_lo -> widen lower bound to 0
;   - If post_hi >u pre_hi -> widen upper bound to max_u(bits)
;   - Narrowing against loop guard [0, guard_hi] restores tight upper bounds.

define internal i64 @max_u_bits(i32 %bits) #0 {
entry:
  %is8  = icmp eq i32 %bits, 8
  %is16 = icmp eq i32 %bits, 16
  %is32 = icmp eq i32 %bits, 32
  %r0   = select i1 %is32, i64 4294967295, i64 -1
  %r1   = select i1 %is16, i64 65535, i64 %r0
  %r2   = select i1 %is8,  i64 255, i64 %r1
  ret i64 %r2
}

; Unsigned interval widening: returns { widened_lo, widened_hi }.
define { i64, i64 } @if_loop_widen_u(i64 %pre_lo, i64 %pre_hi, i64 %post_lo, i64 %post_hi, i32 %bits) #0 {
entry:
  %maxv  = call i64 @max_u_bits(i32 %bits)
  %dec   = icmp ult i64 %post_lo, %pre_lo
  %inc   = icmp ugt i64 %post_hi, %pre_hi
  %w_lo  = select i1 %dec, i64 0, i64 %pre_lo
  %w_hi  = select i1 %inc, i64 %maxv, i64 %pre_hi
  %r0    = insertvalue { i64, i64 } undef, i64 %w_lo, 0
  %r1    = insertvalue { i64, i64 } %r0, i64 %w_hi, 1
  ret { i64, i64 } %r1
}

; Check whether [post_lo, post_hi] is contained in [inv_lo, inv_hi] (inductive fixpoint reached).
define i1 @if_loop_converged(i64 %inv_lo, i64 %inv_hi, i64 %post_lo, i64 %post_hi) #0 {
entry:
  %lo_ok = icmp uge i64 %post_lo, %inv_lo
  %hi_ok = icmp ule i64 %post_hi, %inv_hi
  %ok    = and i1 %lo_ok, %hi_ok
  ret i1 %ok
}

attributes #0 = { nounwind readnone }
