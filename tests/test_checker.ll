; IronFlare Ring-0 Proof Checker Soundness, Tamper-Rejection & Throughput Test (Pure LLVM IR)
; Exit code: 0 = all tests passed; 1..10 = specific failing test.

%struct.ProofStep = type { i32, i32, i32, i32, i32, i32 }

declare void @if_arena_reset()
declare i32  @if_term_intern(i8, i8, i16, i32, i32)
declare i32  @if_check_proof(ptr, i32, ptr, i32, i32, ptr)

@bench_steps = internal global [10000 x %struct.ProofStep] zeroinitializer, align 64

define internal void @set_step(ptr %arr, i64 %idx, i32 %r, i32 %c, i32 %p0, i32 %p1, i32 %a0, i32 %a1) {
entry:
  %f0 = getelementptr inbounds %struct.ProofStep, ptr %arr, i64 %idx, i32 0
  %f1 = getelementptr inbounds %struct.ProofStep, ptr %arr, i64 %idx, i32 1
  %f2 = getelementptr inbounds %struct.ProofStep, ptr %arr, i64 %idx, i32 2
  %f3 = getelementptr inbounds %struct.ProofStep, ptr %arr, i64 %idx, i32 3
  %f4 = getelementptr inbounds %struct.ProofStep, ptr %arr, i64 %idx, i32 4
  %f5 = getelementptr inbounds %struct.ProofStep, ptr %arr, i64 %idx, i32 5
  store i32 %r,  ptr %f0, align 4
  store i32 %c,  ptr %f1, align 4
  store i32 %p0, ptr %f2, align 4
  store i32 %p1, ptr %f3, align 4
  store i32 %a0, ptr %f4, align 4
  store i32 %a1, ptr %f5, align 4
  ret void
}

define i32 @main() {
entry:
  %steps   = alloca [8 x %struct.ProofStep], align 32
  %assump  = alloca [4 x i32], align 16
  %rcpt    = alloca [32 x i8], align 32

  call void @if_arena_reset()

  ; Build terms:
  ;   c0 = 0, c6 = 6, c2 = 2, c3 = 3, c8 = 8, c_max = 0xFFFFFFFFFFFFFFFF (u64::MAX)
  %c0    = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 0, i32 0)
  %c2    = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 2, i32 0)
  %c3    = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 3, i32 0)
  %c6    = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 6, i32 0)
  %cmax  = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 -1, i32 -1)
  %v_n   = call i32 @if_term_intern(i8 2, i8 64, i16 0, i32 0, i32 0) ; var num
  %v_d   = call i32 @if_term_intern(i8 2, i8 64, i16 0, i32 1, i32 0) ; var den

  ; Test 1: Valid proof of Anneal's unchecked_div_exact(num, den) under assumptions:
  ;   A0: den != 0, A1: (num % den) == 0 => DIV_EXACT_SAFE(num, den)
  %ne_d0  = call i32 @if_term_intern(i8 21, i8 1, i16 0, i32 %v_d, i32 %c0)
  %rem_nd = call i32 @if_term_intern(i8 15, i8 64, i16 0, i32 %v_n, i32 %v_d)
  %eq_r0  = call i32 @if_term_intern(i8 20, i8 1, i16 0, i32 %rem_nd, i32 %c0)
  %g_div  = call i32 @if_term_intern(i8 32, i8 1, i16 0, i32 %v_n, i32 %v_d)

  %a0p = getelementptr inbounds [4 x i32], ptr %assump, i64 0, i64 0
  %a1p = getelementptr inbounds [4 x i32], ptr %assump, i64 0, i64 1
  store i32 %ne_d0, ptr %a0p, align 4
  store i32 %eq_r0, ptr %a1p, align 4

  call void @set_step(ptr %steps, i64 0, i32 1,  i32 %ne_d0, i32 0, i32 0, i32 0, i32 0)
  call void @set_step(ptr %steps, i64 1, i32 1,  i32 %eq_r0, i32 0, i32 0, i32 0, i32 0)
  call void @set_step(ptr %steps, i64 2, i32 11, i32 %g_div, i32 0, i32 1, i32 0, i32 0)

  %r1 = call i32 @if_check_proof(ptr %steps, i32 3, ptr %assump, i32 2, i32 %g_div, ptr %rcpt)
  %ok1 = icmp eq i32 %r1, 0
  br i1 %ok1, label %t2, label %fail1

; Test 2: Forged assumption MUST be rejected with ERR_FORGED_ASSUMPTION (4)
t2:
  %r2 = call i32 @if_check_proof(ptr %steps, i32 3, ptr %assump, i32 0, i32 %g_div, ptr %rcpt)
  %ok2 = icmp eq i32 %r2, 4
  br i1 %ok2, label %t3, label %fail2

; Test 3: Unsound constant unchecked_div_exact(6, 0) MUST fail with ERR_ARITH_UNSOUND (7)
t3:
  %bad_div0 = call i32 @if_term_intern(i8 32, i8 1, i16 0, i32 %c6, i32 %c0)
  call void @set_step(ptr %steps, i64 0, i32 10, i32 %bad_div0, i32 0, i32 0, i32 0, i32 0)
  %r3 = call i32 @if_check_proof(ptr %steps, i32 1, ptr %assump, i32 0, i32 %bad_div0, ptr %rcpt)
  %ok3 = icmp eq i32 %r3, 7
  br i1 %ok3, label %t4, label %fail3

; Test 4: Valid constant unchecked_div_exact(6, 3) MUST pass (0)
t4:
  %good_div = call i32 @if_term_intern(i8 32, i8 1, i16 0, i32 %c6, i32 %c3)
  call void @set_step(ptr %steps, i64 0, i32 10, i32 %good_div, i32 0, i32 0, i32 0, i32 0)
  %r4 = call i32 @if_check_proof(ptr %steps, i32 1, ptr %assump, i32 0, i32 %good_div, ptr %rcpt)
  %ok4 = icmp eq i32 %r4, 0
  br i1 %ok4, label %t5, label %fail4

; Test 5: Overflowing u64::MAX + 2 MUST fail NO_OVERFLOW_CONST with ERR_ARITH_UNSOUND (7)
t5:
  %add_ov = call i32 @if_term_intern(i8 10, i8 64, i16 0, i32 %cmax, i32 %c2)
  %no_ov  = call i32 @if_term_intern(i8 30, i8 1,  i16 0, i32 %add_ov, i32 0)
  call void @set_step(ptr %steps, i64 0, i32 14, i32 %no_ov, i32 0, i32 0, i32 0, i32 0)
  %r5 = call i32 @if_check_proof(ptr %steps, i32 1, ptr %assump, i32 0, i32 %no_ov, ptr %rcpt)
  %ok5 = icmp eq i32 %r5, 7
  br i1 %ok5, label %t6, label %fail5

; Test 6: Non-overflowing 2 + 3 == 5 and NO_OVERFLOW_CONST(2 + 3) MUST pass (0)
t6:
  %add_ok = call i32 @if_term_intern(i8 10, i8 64, i16 0, i32 %c2, i32 %c3)
  %no_ok  = call i32 @if_term_intern(i8 30, i8 1,  i16 0, i32 %add_ok, i32 0)
  call void @set_step(ptr %steps, i64 0, i32 14, i32 %no_ok, i32 0, i32 0, i32 0, i32 0)
  %r6 = call i32 @if_check_proof(ptr %steps, i32 1, ptr %assump, i32 0, i32 %no_ok, ptr %rcpt)
  %ok6 = icmp eq i32 %r6, 0
  br i1 %ok6, label %t7, label %fail6

; Test 7: Cyclic / forward premise reference MUST fail with ERR_PREMISE_OOB_OR_CYCLE (5)
t7:
  %eq_00 = call i32 @if_term_intern(i8 20, i8 1, i16 0, i32 %c0, i32 %c0)
  call void @set_step(ptr %steps, i64 0, i32 3, i32 %eq_00, i32 0, i32 0, i32 0, i32 0) ; prem0 == 0 == cur_step!
  %r7 = call i32 @if_check_proof(ptr %steps, i32 1, ptr %assump, i32 0, i32 %eq_00, ptr %rcpt)
  %ok7 = icmp eq i32 %r7, 5
  br i1 %ok7, label %t8, label %fail7

; Test 8: Profile v2 PTR_SAFE derivation from ULT bounds + non-null + align=8
t8:
  %v_ptr  = call i32 @if_term_intern(i8 2, i8 64, i16 0, i32 10, i32 0)
  %v_len  = call i32 @if_term_intern(i8 2, i8 64, i16 0, i32 11, i32 0)
  %v_idx  = call i32 @if_term_intern(i8 2, i8 64, i16 0, i32 12, i32 0)
  %ult_il = call i32 @if_term_intern(i8 22, i8 1, i16 0, i32 %v_idx, i32 %v_len)
  %bnd_il = call i32 @if_term_intern(i8 34, i8 1, i16 0, i32 %v_idx, i32 %v_len)
  %ne_p0  = call i32 @if_term_intern(i8 21, i8 1, i16 0, i32 %v_ptr, i32 %c0)
  %ptr_ok = call i32 @if_term_intern(i8 35, i8 1, i16 0, i32 %v_ptr, i32 %v_len)

  store i32 %ult_il, ptr %a0p, align 4
  store i32 %ne_p0,  ptr %a1p, align 4

  call void @set_step(ptr %steps, i64 0, i32 1,  i32 %ult_il, i32 0, i32 0, i32 0, i32 0)
  call void @set_step(ptr %steps, i64 1, i32 12, i32 %bnd_il, i32 0, i32 0, i32 0, i32 0)
  call void @set_step(ptr %steps, i64 2, i32 1,  i32 %ne_p0,  i32 0, i32 0, i32 0, i32 0)
  call void @set_step(ptr %steps, i64 3, i32 15, i32 %ptr_ok, i32 1, i32 2, i32 8, i32 0)

  %r8 = call i32 @if_check_proof(ptr %steps, i32 4, ptr %assump, i32 2, i32 %ptr_ok, ptr %rcpt)
  %ok8 = icmp eq i32 %r8, 0
  br i1 %ok8, label %t9_init, label %fail8

; Test 9: 10,000-step linear O(P) proof stream throughput & receipt hashing
t9_init:
  call void @set_step(ptr @bench_steps, i64 0, i32 2, i32 %eq_00, i32 %c0, i32 0, i32 0, i32 0)
  br label %t9_loop

t9_loop:
  %k = phi i64 [ 1, %t9_init ], [ %k_next, %t9_loop ]
  %k_prev = sub i64 %k, 1
  %k_prev32 = trunc i64 %k_prev to i32
  call void @set_step(ptr @bench_steps, i64 %k, i32 3, i32 %eq_00, i32 %k_prev32, i32 0, i32 0, i32 0)
  %k_next = add nuw nsw i64 %k, 1
  %done9 = icmp eq i64 %k_next, 10000
  br i1 %done9, label %t9_run, label %t9_loop

t9_run:
  %r9 = call i32 @if_check_proof(ptr @bench_steps, i32 10000, ptr %assump, i32 0, i32 %eq_00, ptr %rcpt)
  %ok9 = icmp eq i32 %r9, 0
  br i1 %ok9, label %pass, label %fail9

pass:
  ret i32 0
fail1:
  ret i32 1
fail2:
  ret i32 2
fail3:
  ret i32 3
fail4:
  ret i32 4
fail5:
  ret i32 5
fail6:
  ret i32 6
fail7:
  ret i32 7
fail8:
  ret i32 8
fail9:
  ret i32 9
}
