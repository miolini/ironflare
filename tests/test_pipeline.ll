; IronFlare End-to-End Pipeline Test Suite (Pure LLVM IR)
; Exercises: Ring-1 mir_validate.ll -> MLIR ssa_wp.mlir -> LLVM bv_interval.ll ->
;            Ring-0 MLIR mir_v1/v2.mlir -> Ring-0 arena.ll + checker.ll + sha256.ll!
; Exit code: 0 = all 8 end-to-end tests + 10,000-op MIR benchmark passed.

%struct.MirHeader  = type { i32, i32, i32, i32, i32, i32, i32, i32 }
%struct.MirSpec    = type { i64, i64, i64 }
%struct.MirPrecond = type { i32, i32, i32, i32, i64, i64 }
%struct.MirInst    = type { i32, i32, i32, i32, i32, i32, i64 }

declare i32 @if_verify_mir_buffer(ptr, i64, ptr, ptr, ptr)

@buf = internal global [400000 x i8] zeroinitializer, align 64

define internal void @write_hdr(i32 %prof, i32 %nloc, i32 %ninst, i32 %ovchk, i32 %skind, i32 %npre, i64 %slo, i64 %shi) {
entry:
  %h0 = getelementptr inbounds %struct.MirHeader, ptr @buf, i64 0, i32 0
  %h1 = getelementptr inbounds %struct.MirHeader, ptr @buf, i64 0, i32 1
  %h2 = getelementptr inbounds %struct.MirHeader, ptr @buf, i64 0, i32 2
  %h3 = getelementptr inbounds %struct.MirHeader, ptr @buf, i64 0, i32 3
  %h4 = getelementptr inbounds %struct.MirHeader, ptr @buf, i64 0, i32 4
  %h5 = getelementptr inbounds %struct.MirHeader, ptr @buf, i64 0, i32 5
  %h6 = getelementptr inbounds %struct.MirHeader, ptr @buf, i64 0, i32 6
  %h7 = getelementptr inbounds %struct.MirHeader, ptr @buf, i64 0, i32 7
  store i32 1380795977, ptr %h0, align 4
  store i32 1,          ptr %h1, align 4
  store i32 %prof,      ptr %h2, align 4
  store i32 %nloc,      ptr %h3, align 4
  store i32 %ninst,     ptr %h4, align 4
  store i32 %ovchk,     ptr %h5, align 4
  store i32 %skind,     ptr %h6, align 4
  store i32 %npre,      ptr %h7, align 4

  %sp = getelementptr inbounds i8, ptr @buf, i64 32
  %s0 = getelementptr inbounds %struct.MirSpec, ptr %sp, i64 0, i32 0
  %s1 = getelementptr inbounds %struct.MirSpec, ptr %sp, i64 0, i32 1
  %s2 = getelementptr inbounds %struct.MirSpec, ptr %sp, i64 0, i32 2
  store i64 %slo, ptr %s0, align 8
  store i64 %shi, ptr %s1, align 8
  store i64 64,   ptr %s2, align 8
  ret void
}

define internal void @write_pre(i64 %idx, i32 %kind, i32 %la, i32 %lb, i64 %lo, i64 %hi) {
entry:
  %base = getelementptr inbounds i8, ptr @buf, i64 56
  %p0 = getelementptr inbounds %struct.MirPrecond, ptr %base, i64 %idx, i32 0
  %p1 = getelementptr inbounds %struct.MirPrecond, ptr %base, i64 %idx, i32 1
  %p2 = getelementptr inbounds %struct.MirPrecond, ptr %base, i64 %idx, i32 2
  %p3 = getelementptr inbounds %struct.MirPrecond, ptr %base, i64 %idx, i32 3
  %p4 = getelementptr inbounds %struct.MirPrecond, ptr %base, i64 %idx, i32 4
  %p5 = getelementptr inbounds %struct.MirPrecond, ptr %base, i64 %idx, i32 5
  store i32 %kind, ptr %p0, align 4
  store i32 %la,   ptr %p1, align 4
  store i32 %lb,   ptr %p2, align 4
  store i32 0,     ptr %p3, align 4
  store i64 %lo,   ptr %p4, align 8
  store i64 %hi,   ptr %p5, align 8
  ret void
}

define internal void @write_inst(i32 %npre, i64 %idx, i32 %op, i32 %dst, i32 %lhs, i32 %rhs, i32 %bits, i64 %imm) {
entry:
  %npre64 = zext i32 %npre to i64
  %poff   = mul nuw i64 %npre64, 32
  %off    = add nuw i64 56, %poff
  %base   = getelementptr inbounds i8, ptr @buf, i64 %off
  %i0 = getelementptr inbounds %struct.MirInst, ptr %base, i64 %idx, i32 0
  %i1 = getelementptr inbounds %struct.MirInst, ptr %base, i64 %idx, i32 1
  %i2 = getelementptr inbounds %struct.MirInst, ptr %base, i64 %idx, i32 2
  %i3 = getelementptr inbounds %struct.MirInst, ptr %base, i64 %idx, i32 3
  %i4 = getelementptr inbounds %struct.MirInst, ptr %base, i64 %idx, i32 4
  %i5 = getelementptr inbounds %struct.MirInst, ptr %base, i64 %idx, i32 5
  %i6 = getelementptr inbounds %struct.MirInst, ptr %base, i64 %idx, i32 6
  store i32 %op,   ptr %i0, align 4
  store i32 %dst,  ptr %i1, align 4
  store i32 %lhs,  ptr %i2, align 4
  store i32 %rhs,  ptr %i3, align 4
  store i32 %bits, ptr %i4, align 4
  store i32 0,     ptr %i5, align 4
  store i64 %imm,  ptr %i6, align 8
  ret void
}

define i32 @main() {
entry:
  %rcpt  = alloca [32 x i8], align 32
  %steps = alloca i32, align 4
  %nodes = alloca i32, align 4

  ; Test 1: Anneal scalar fixture `fn zero() -> u64 { 0 }` with spec `_0 == 0` -> VERIFIED (0)
  call void @write_hdr(i32 1, i32 2, i32 2, i32 1, i32 1, i32 0, i64 0, i64 0)
  call void @write_inst(i32 0, i64 0, i32 1,  i32 0, i32 0, i32 0, i32 64, i64 0)
  call void @write_inst(i32 0, i64 1, i32 21, i32 0, i32 0, i32 0, i32 64, i64 0)
  %r1 = call i32 @if_verify_mir_buffer(ptr @buf, i64 120, ptr %rcpt, ptr %steps, ptr %nodes)
  %ok1 = icmp eq i32 %r1, 0
  br i1 %ok1, label %t2, label %fail1

t2:
  ; Test 2: Buggy `fn zero() -> u64 { 1 }` with spec `_0 == 0` -> FAILED_SPEC (1)
  call void @write_hdr(i32 1, i32 2, i32 2, i32 1, i32 1, i32 0, i64 0, i64 0)
  call void @write_inst(i32 0, i64 0, i32 1,  i32 0, i32 0, i32 0, i32 64, i64 1)
  call void @write_inst(i32 0, i64 1, i32 21, i32 0, i32 0, i32 0, i32 64, i64 0)
  %r2 = call i32 @if_verify_mir_buffer(ptr @buf, i64 120, ptr %rcpt, ptr %steps, ptr %nodes)
  %ok2 = icmp eq i32 %r2, 1
  br i1 %ok2, label %t3, label %fail2

t3:
  ; Test 3: `unchecked_div_exact(num, den)` WITH preconditions (den != 0, num % den == 0) -> VERIFIED (0)
  call void @write_hdr(i32 1, i32 3, i32 2, i32 1, i32 0, i32 2, i64 0, i64 0)
  call void @write_pre(i64 0, i32 2, i32 2, i32 0, i64 0, i64 0) ; _2 != 0
  call void @write_pre(i64 1, i32 3, i32 1, i32 2, i64 0, i64 0) ; _1 % _2 == 0
  call void @write_inst(i32 2, i64 0, i32 11, i32 0, i32 1, i32 2, i32 64, i64 0)
  call void @write_inst(i32 2, i64 1, i32 21, i32 0, i32 0, i32 0, i32 64, i64 0)
  %r3 = call i32 @if_verify_mir_buffer(ptr @buf, i64 184, ptr %rcpt, ptr %steps, ptr %nodes)
  %ok3 = icmp eq i32 %r3, 0
  br i1 %ok3, label %t4, label %fail3

t4:
  ; Test 4: `1usize.unchecked_div_exact(0)` WITHOUT precondition -> FAILED_UB (2)
  call void @write_hdr(i32 1, i32 3, i32 4, i32 1, i32 0, i32 0, i64 0, i64 0)
  call void @write_inst(i32 0, i64 0, i32 1,  i32 1, i32 0, i32 0, i32 64, i64 1)
  call void @write_inst(i32 0, i64 1, i32 1,  i32 2, i32 0, i32 0, i32 64, i64 0)
  call void @write_inst(i32 0, i64 2, i32 11, i32 0, i32 1, i32 2, i32 64, i64 0)
  call void @write_inst(i32 0, i64 3, i32 21, i32 0, i32 0, i32 0, i32 64, i64 0)
  %r4 = call i32 @if_verify_mir_buffer(ptr @buf, i64 184, ptr %rcpt, ptr %steps, ptr %nodes)
  %ok4 = icmp eq i32 %r4, 2
  br i1 %ok4, label %t5, label %fail4

t5:
  ; Test 5: Profile v2 bounds-checked slice indexing (`if idx < len { slice[idx] }`) -> VERIFIED (0)
  call void @write_hdr(i32 2, i32 3, i32 3, i32 1, i32 0, i32 0, i64 0, i64 0)
  call void @write_inst(i32 0, i64 0, i32 19, i32 0, i32 1, i32 2, i32 64, i64 0) ; assume _1 < _2
  call void @write_inst(i32 0, i64 1, i32 17, i32 0, i32 1, i32 2, i32 64, i64 8) ; slice_index(_1, _2, 8)
  call void @write_inst(i32 0, i64 2, i32 21, i32 0, i32 0, i32 0, i32 64, i64 0)
  %r5 = call i32 @if_verify_mir_buffer(ptr @buf, i64 152, ptr %rcpt, ptr %steps, ptr %nodes)
  %ok5 = icmp eq i32 %r5, 0
  br i1 %ok5, label %t6, label %fail5

t6:
  ; Test 6: Profile v2 unchecked slice indexing without guard -> FAILED_UB (2)
  call void @write_hdr(i32 2, i32 3, i32 2, i32 1, i32 0, i32 0, i64 0, i64 0)
  call void @write_inst(i32 0, i64 0, i32 17, i32 0, i32 1, i32 2, i32 64, i64 8)
  call void @write_inst(i32 0, i64 1, i32 21, i32 0, i32 0, i32 0, i32 64, i64 0)
  %r6 = call i32 @if_verify_mir_buffer(ptr @buf, i64 120, ptr %rcpt, ptr %steps, ptr %nodes)
  %ok6 = icmp eq i32 %r6, 2
  br i1 %ok6, label %t7, label %fail6

t7:
  ; Test 7: Fail-closed Profile v1 rejecting Profile v2 slice_index op -> UNSUPPORTED (4)
  call void @write_hdr(i32 1, i32 3, i32 2, i32 1, i32 0, i32 0, i64 0, i64 0)
  call void @write_inst(i32 0, i64 0, i32 17, i32 0, i32 1, i32 2, i32 64, i64 8)
  call void @write_inst(i32 0, i64 1, i32 21, i32 0, i32 0, i32 0, i32 64, i64 0)
  %r7 = call i32 @if_verify_mir_buffer(ptr @buf, i64 120, ptr %rcpt, ptr %steps, ptr %nodes)
  %ok7 = icmp eq i32 %r7, 4
  br i1 %ok7, label %t8_init, label %fail7

t8_init:
  ; Test 8: 10,000-instruction MIR arithmetic chain verifying `_0 == 10000` (O(N) scaling)
  ; _0 = 0; _1 = 1; repeat 10000 times: _0 = checked_add(_0, _1); ret _0 (spec: _0 == 10000)
  call void @write_hdr(i32 1, i32 2, i32 10003, i32 1, i32 1, i32 0, i64 10000, i64 10000)
  call void @write_inst(i32 0, i64 0, i32 1, i32 0, i32 0, i32 0, i32 64, i64 0)
  call void @write_inst(i32 0, i64 1, i32 1, i32 1, i32 0, i32 0, i32 64, i64 1)
  br label %t8_loop

t8_loop:
  %k = phi i64 [ 2, %t8_init ], [ %k_next, %t8_loop ]
  call void @write_inst(i32 0, i64 %k, i32 3, i32 0, i32 0, i32 1, i32 64, i64 0)
  %k_next = add nuw nsw i64 %k, 1
  %done8 = icmp eq i64 %k_next, 10002
  br i1 %done8, label %t8_run, label %t8_loop

t8_run:
  call void @write_inst(i32 0, i64 10002, i32 21, i32 0, i32 0, i32 0, i32 64, i64 0)
  %r8 = call i32 @if_verify_mir_buffer(ptr @buf, i64 320152, ptr %rcpt, ptr %steps, ptr %nodes)
  %ok8 = icmp eq i32 %r8, 0
  br i1 %ok8, label %t9_tnum_div_exact, label %fail8

; Test 9: tnum left-shift trailing-zero divisibility: unchecked_div_exact(x << 3, 8) -> VERIFIED (0)
t9_tnum_div_exact:
  ; _1 = unconstrained x; _2 = 3; _3 = 8; _4 = _1 << _2; _0 = unchecked_div_exact(_4, _3); ret _0
  call void @write_hdr(i32 1, i32 5, i32 5, i32 1, i32 0, i32 0, i64 0, i64 0)
  call void @write_inst(i32 0, i64 0, i32 1,  i32 2, i32 0, i32 0, i32 64, i64 3)
  call void @write_inst(i32 0, i64 1, i32 1,  i32 3, i32 0, i32 0, i32 64, i64 8)
  call void @write_inst(i32 0, i64 2, i32 12, i32 4, i32 1, i32 2, i32 64, i64 0)
  call void @write_inst(i32 0, i64 3, i32 11, i32 0, i32 4, i32 3, i32 64, i64 0)
  call void @write_inst(i32 0, i64 4, i32 21, i32 0, i32 0, i32 0, i32 64, i64 0)
  %r9 = call i32 @if_verify_mir_buffer(ptr @buf, i64 216, ptr %rcpt, ptr %steps, ptr %nodes)
  %ok9 = icmp eq i32 %r9, 0
  br i1 %ok9, label %pass, label %fail9

pass:  ret i32 0
fail1: ret i32 1
fail2: ret i32 2
fail3: ret i32 3
fail4: ret i32 4
fail5: ret i32 5
fail6: ret i32 6
fail7: ret i32 7
fail8: ret i32 8
fail9: ret i32 9
}
