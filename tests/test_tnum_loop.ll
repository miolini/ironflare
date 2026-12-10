; IronFlare tnum Reduced-Product, Loop Widening & Ring-0 Rules 17-18 Test Suite (Pure LLVM IR)
; Exit code: 0 = all 7 tests passed.

%struct.ProofStep = type { i32, i32, i32, i32, i32, i32 }

declare { i64, i64 } @if_tnum_and(i64, i64, i64, i64)
declare { i64, i64 } @if_tnum_or(i64, i64, i64, i64)
declare { i64, i64 } @if_tnum_add(i64, i64, i64, i64)
declare { i64, i64 } @if_tnum_tighten_interval(i64, i64, i64, i64)
declare { i64, i64 } @if_loop_widen_u(i64, i64, i64, i64, i32)
declare i1           @if_loop_converged(i64, i64, i64, i64)

declare void @if_arena_reset()
declare i32  @if_term_intern(i8, i8, i16, i32, i32)
declare i32  @if_check_proof(ptr, i32, ptr, i32, i32, ptr)

define i32 @main() {
entry:
  ; 1. tnum_and(unknown, const 7) -> (val=0, mask=7), reduced product -> [0, 7]
  %a1 = call { i64, i64 } @if_tnum_and(i64 0, i64 -1, i64 7, i64 0)
  %a1v = extractvalue { i64, i64 } %a1, 0
  %a1m = extractvalue { i64, i64 } %a1, 1
  %rp1 = call { i64, i64 } @if_tnum_tighten_interval(i64 0, i64 -1, i64 %a1v, i64 %a1m)
  %lo1 = extractvalue { i64, i64 } %rp1, 0
  %hi1 = extractvalue { i64, i64 } %rp1, 1
  %ok1a = icmp eq i64 %lo1, 0
  %ok1b = icmp eq i64 %hi1, 7
  %ok1  = and i1 %ok1a, %ok1b
  br i1 %ok1, label %t2, label %fail1

t2:
  ; 2. tnum_or(unknown, const 1) -> (val=1, mask=~1), reduced product -> lo >= 1 (non-zero!)
  %o2 = call { i64, i64 } @if_tnum_or(i64 0, i64 -1, i64 1, i64 0)
  %o2v = extractvalue { i64, i64 } %o2, 0
  %o2m = extractvalue { i64, i64 } %o2, 1
  %rp2 = call { i64, i64 } @if_tnum_tighten_interval(i64 0, i64 -1, i64 %o2v, i64 %o2m)
  %lo2 = extractvalue { i64, i64 } %rp2, 0
  %ok2 = icmp eq i64 %lo2, 1
  br i1 %ok2, label %t3, label %fail2

t3:
  ; 3. tnum_add((val=0, mask=7), (val=8, mask=0)) -> (val=8, mask=7) -> [8, 15]
  %s3 = call { i64, i64 } @if_tnum_add(i64 0, i64 7, i64 8, i64 0)
  %s3v = extractvalue { i64, i64 } %s3, 0
  %s3m = extractvalue { i64, i64 } %s3, 1
  %ok3a = icmp eq i64 %s3v, 8
  %ok3b = icmp eq i64 %s3m, 7
  %ok3  = and i1 %ok3a, %ok3b
  br i1 %ok3, label %t4, label %fail3

t4:
  ; 4. Bourdoncle loop widening: [0, 0] -> [0, 1] widens to [0, 255] on u8; converged check
  %w4 = call { i64, i64 } @if_loop_widen_u(i64 0, i64 0, i64 0, i64 1, i32 8)
  %wlo = extractvalue { i64, i64 } %w4, 0
  %whi = extractvalue { i64, i64 } %w4, 1
  %cv  = call i1 @if_loop_converged(i64 %wlo, i64 %whi, i64 0, i64 100)
  %ok4a = icmp eq i64 %wlo, 0
  %ok4b = icmp eq i64 %whi, 255
  %ok4_1 = and i1 %ok4a, %ok4b
  %ok4   = and i1 %ok4_1, %cv
  br i1 %ok4, label %t5, label %fail4

t5:
  ; 5. Ring-0 RULE_TNUM_FACT (18): valid (val=0, mask=7) < 8 passes; invalid (val=1, mask=1) fails!
  call void @if_arena_reset()
  %steps  = alloca [2 x %struct.ProofStep], align 32
  %assump = alloca [2 x i32], align 16
  %rcpt   = alloca [32 x i8], align 32

  %vx   = call i32 @if_term_intern(i8 2, i8 64, i16 0, i32 1, i32 0)
  %c_ok = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 0, i32 7)
  %tf_ok = call i32 @if_term_intern(i8 43, i8 1, i16 0, i32 %vx, i32 %c_ok)

  %p0 = getelementptr inbounds [2 x %struct.ProofStep], ptr %steps, i64 0, i64 0, i32 0
  %p1 = getelementptr inbounds [2 x %struct.ProofStep], ptr %steps, i64 0, i64 0, i32 1
  %p2 = getelementptr inbounds [2 x %struct.ProofStep], ptr %steps, i64 0, i64 0, i32 2
  %p3 = getelementptr inbounds [2 x %struct.ProofStep], ptr %steps, i64 0, i64 0, i32 3
  %p4 = getelementptr inbounds [2 x %struct.ProofStep], ptr %steps, i64 0, i64 0, i32 4
  %p5 = getelementptr inbounds [2 x %struct.ProofStep], ptr %steps, i64 0, i64 0, i32 5
  store i32 18,     ptr %p0, align 4
  store i32 %tf_ok, ptr %p1, align 4
  store i32 0,      ptr %p2, align 4
  store i32 0,      ptr %p3, align 4
  store i32 2,      ptr %p4, align 4 ; mode 2: (val|mask) < arg1
  store i32 8,      ptr %p5, align 4 ; bound = 8
  %r5 = call i32 @if_check_proof(ptr %steps, i32 1, ptr %assump, i32 0, i32 %tf_ok, ptr %rcpt)
  %ok5 = icmp eq i32 %r5, 0
  br i1 %ok5, label %t6, label %fail5

t6:
  ; 6. Overlapping tnum (val=1, mask=1 => val&mask != 0) MUST be rejected by Ring-0 (ERR_ARITH_UNSOUND=7)
  %c_bad  = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 1, i32 1)
  %tf_bad = call i32 @if_term_intern(i8 43, i8 1, i16 0, i32 %vx, i32 %c_bad)
  store i32 %tf_bad, ptr %p1, align 4
  %r6 = call i32 @if_check_proof(ptr %steps, i32 1, ptr %assump, i32 0, i32 %tf_bad, ptr %rcpt)
  %ok6 = icmp eq i32 %r6, 7
  br i1 %ok6, label %pass, label %fail6

pass:  ret i32 0
fail1: ret i32 1
fail2: ret i32 2
fail3: ret i32 3
fail4: ret i32 4
fail5: ret i32 5
fail6: ret i32 6
}
