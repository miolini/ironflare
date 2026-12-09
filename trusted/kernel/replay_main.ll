; IronFlare Standalone Out-of-Process Ring-0 Proof Replay Kernel (Pure LLVM IR)
;
; Analogous to Anneal's external `nanoda`/`con-ron` kernel replay, built in pure LLVM IR.
; Links ONLY Ring-0 objects (arena.o, sha256.o, checker.o) — ZERO Ring-1, ZERO engine/.
;
; Usage: ironflare-replay <path-to-cert.ifcert>
; Exit code: 0 = REPLAY=OK (independently certified), non-zero = REPLAY=FAIL.

%struct.CertHdr   = type { i32, i32, i32, i32, i32, i32 }
%struct.CertTerm  = type { i8, i8, i16, i32, i32 }
%struct.ProofStep = type { i32, i32, i32, i32, i32, i32 }

declare i32  @open(ptr nocapture readonly, i32, ...)
declare i64  @read(i32, ptr nocapture, i64)
declare i32  @close(i32)
declare i32  @printf(ptr nocapture readonly, ...)

declare void @if_arena_reset()
declare i32  @if_term_intern(i8, i8, i16, i32, i32)
declare i32  @if_check_proof(ptr, i32, ptr, i32, i32, ptr)

@cert_buf  = internal global [2400000 x i8] zeroinitializer, align 64
@hex_chars = private unnamed_addr constant [17 x i8] c"0123456789abcdef\00"
@fmt_ok    = private unnamed_addr constant [24 x i8] c"REPLAY=OK RECEIPT=%s\0A\00\00\00"
@fmt_fail  = private unnamed_addr constant [24 x i8] c"REPLAY=FAIL CODE=%d\0A\00\00\00\00"

define i32 @main(i32 %argc, ptr %argv) {
entry:
  %has_arg = icmp sge i32 %argc, 2
  br i1 %has_arg, label %open_f, label %fail_io

open_f:
  %p_arg1 = getelementptr inbounds ptr, ptr %argv, i64 1
  %path   = load ptr, ptr %p_arg1, align 8
  %fd     = call i32 (ptr, i32, ...) @open(ptr %path, i32 0)
  %fd_ok  = icmp sge i32 %fd, 0
  br i1 %fd_ok, label %read_loop, label %fail_io

read_loop:
  %tot = phi i64 [ 0, %open_f ], [ %tot_next, %read_more ]
  %rem = sub i64 2400000, %tot
  %can = icmp ugt i64 %rem, 0
  br i1 %can, label %do_read, label %done_read

do_read:
  %dp = getelementptr inbounds [2400000 x i8], ptr @cert_buf, i64 0, i64 %tot
  %nr = call i64 @read(i32 %fd, ptr %dp, i64 %rem)
  %got = icmp sgt i64 %nr, 0
  br i1 %got, label %read_more, label %done_read

read_more:
  %tot_next = add i64 %tot, %nr
  br label %read_loop

done_read:
  %cl = call i32 @close(i32 %fd)
  %min_ok = icmp uge i64 %tot, 24
  br i1 %min_ok, label %chk_hdr, label %fail_hdr

chk_hdr:
  %p_mag  = getelementptr inbounds %struct.CertHdr, ptr @cert_buf, i64 0, i32 0
  %p_ver  = getelementptr inbounds %struct.CertHdr, ptr @cert_buf, i64 0, i32 1
  %p_nt   = getelementptr inbounds %struct.CertHdr, ptr @cert_buf, i64 0, i32 2
  %p_na   = getelementptr inbounds %struct.CertHdr, ptr @cert_buf, i64 0, i32 3
  %p_ns   = getelementptr inbounds %struct.CertHdr, ptr @cert_buf, i64 0, i32 4
  %p_goal = getelementptr inbounds %struct.CertHdr, ptr @cert_buf, i64 0, i32 5

  %mag  = load i32, ptr %p_mag,  align 4
  %ver  = load i32, ptr %p_ver,  align 4
  %nt   = load i32, ptr %p_nt,   align 4
  %na   = load i32, ptr %p_na,   align 4
  %ns   = load i32, ptr %p_ns,   align 4
  %goal = load i32, ptr %p_goal, align 4

  %ok_m = icmp eq i32 %mag, 1414677321 ; "ICRT" = 0x54524349
  %ok_v = icmp eq i32 %ver, 1
  %ok_t = icmp ule i32 %nt, 65536
  %ok_a = icmp ule i32 %na, 128
  %ok_s = icmp ule i32 %ns, 65536
  %c1 = and i1 %ok_m, %ok_v
  %c2 = and i1 %ok_t, %ok_a
  %c3 = and i1 %c1, %c2
  %c4 = and i1 %c3, %ok_s
  br i1 %c4, label %chk_sz, label %fail_hdr

chk_sz:
  %nt64 = zext i32 %nt to i64
  %na64 = zext i32 %na to i64
  %ns64 = zext i32 %ns to i64
  %t_sz = mul nuw i64 %nt64, 12
  %a_sz = mul nuw i64 %na64, 4
  %s_sz = mul nuw i64 %ns64, 24
  %o_a  = add nuw i64 24, %t_sz
  %o_s  = add nuw i64 %o_a, %a_sz
  %need = add nuw i64 %o_s, %s_sz
  %fit  = icmp uge i64 %tot, %need
  br i1 %fit, label %intern_init, label %fail_hdr

intern_init:
  call void @if_arena_reset()
  %t_base = getelementptr inbounds i8, ptr @cert_buf, i64 24
  %has_t  = icmp ne i32 %nt, 0
  br i1 %has_t, label %intern_loop, label %run_check

intern_loop:
  %ti = phi i32 [ 0, %intern_init ], [ %ti_next, %intern_ok ]
  %tidx = zext i32 %ti to i64
  %pf0 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 0
  %pf1 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 1
  %pf2 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 2
  %pf3 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 3
  %pf4 = getelementptr inbounds %struct.CertTerm, ptr %t_base, i64 %tidx, i32 4
  %op    = load i8,  ptr %pf0, align 1
  %bits  = load i8,  ptr %pf1, align 1
  %flags = load i16, ptr %pf2, align 2
  %lhs   = load i32, ptr %pf3, align 4
  %rhs   = load i32, ptr %pf4, align 4
  %hid   = call i32 @if_term_intern(i8 %op, i8 %bits, i16 %flags, i32 %lhs, i32 %rhs)
  %ok_id = icmp eq i32 %hid, %ti
  br i1 %ok_id, label %intern_ok, label %fail_intern

intern_ok:
  %ti_next = add nuw nsw i32 %ti, 1
  %t_done  = icmp eq i32 %ti_next, %nt
  br i1 %t_done, label %run_check, label %intern_loop

run_check:
  %a_ptr = getelementptr inbounds i8, ptr @cert_buf, i64 %o_a
  %s_ptr = getelementptr inbounds i8, ptr @cert_buf, i64 %o_s
  %rcpt  = alloca [32 x i8], align 32
  %hex   = alloca [65 x i8], align 16
  %rc    = call i32 @if_check_proof(ptr %s_ptr, i32 %ns, ptr %a_ptr, i32 %na, i32 %goal, ptr %rcpt)
  %ok_rc = icmp eq i32 %rc, 0
  br i1 %ok_rc, label %hex_loop, label %fail_check

hex_loop:
  %hi = phi i64 [ 0, %run_check ], [ %hi_next, %hex_loop ]
  %bp = getelementptr inbounds [32 x i8], ptr %rcpt, i64 0, i64 %hi
  %bv = load i8, ptr %bp, align 1
  %b64 = zext i8 %bv to i64
  %hn = lshr i64 %b64, 4
  %ln = and i64 %b64, 15
  %hp0 = getelementptr inbounds [17 x i8], ptr @hex_chars, i64 0, i64 %hn
  %hp1 = getelementptr inbounds [17 x i8], ptr @hex_chars, i64 0, i64 %ln
  %ch0 = load i8, ptr %hp0, align 1
  %ch1 = load i8, ptr %hp1, align 1
  %o0 = shl i64 %hi, 1
  %o1 = or i64 %o0, 1
  %dp0 = getelementptr inbounds [65 x i8], ptr %hex, i64 0, i64 %o0
  %dp1 = getelementptr inbounds [65 x i8], ptr %hex, i64 0, i64 %o1
  store i8 %ch0, ptr %dp0, align 1
  store i8 %ch1, ptr %dp1, align 1
  %hi_next = add nuw nsw i64 %hi, 1
  %h_done  = icmp eq i64 %hi_next, 32
  br i1 %h_done, label %print_ok, label %hex_loop

print_ok:
  %np = getelementptr inbounds [65 x i8], ptr %hex, i64 0, i64 64
  store i8 0, ptr %np, align 1
  %p1 = call i32 (ptr, ...) @printf(ptr @fmt_ok, ptr %hex)
  ret i32 0

fail_check:
  %p2 = call i32 (ptr, ...) @printf(ptr @fmt_fail, i32 %rc)
  ret i32 1
fail_hdr:
  %p3 = call i32 (ptr, ...) @printf(ptr @fmt_fail, i32 10)
  ret i32 1
fail_intern:
  %p4 = call i32 (ptr, ...) @printf(ptr @fmt_fail, i32 11)
  ret i32 1
fail_io:
  %p5 = call i32 (ptr, ...) @printf(ptr @fmt_fail, i32 12)
  ret i32 2
}
