; IronFlare Native Core CLI Binary (Pure LLVM IR)
;
; Usage: ironflare-core <path-to-ifmr-file>
; Reads IFMR binary file into static flat buffer (zero heap allocation),
; executes Ring-1 validation + MLIR VCGen + LLVM IR solver + Ring-0 proof checker,
; and prints machine-readable result:
;   STATUS=<0..4> STEPS=<n> NODES=<n> RECEIPT=<64-hex-sha256>
; Exit code: matches STATUS (0=VERIFIED, 1=FAILED_SPEC, 2=FAILED_UB, 3=FAILED_RING0, 4=UNSUPPORTED, 5=IO_ERR).

declare i32  @open(ptr nocapture readonly, i32, ...)
declare i64  @read(i32, ptr nocapture, i64)
declare i64  @write(i32, ptr nocapture readonly, i64)
declare i32  @close(i32)
declare i32  @printf(ptr nocapture readonly, ...)
declare i32  @if_verify_mir_buffer(ptr, i64, ptr, ptr, ptr)
declare i64  @if_export_cert(ptr, i64)

@file_buf  = internal global [2200000 x i8] zeroinitializer, align 64
@cert_out  = internal global [2400000 x i8] zeroinitializer, align 64
@hex_chars = private unnamed_addr constant [17 x i8] c"0123456789abcdef\00"
@fmt_out   = private unnamed_addr constant [42 x i8] c"STATUS=%d STEPS=%d NODES=%d RECEIPT=%s\0A\00\00\00"
@fmt_usage = private unnamed_addr constant [32 x i8] c"usage: ironflare-core <ifmr>\0A\00\00\00"

define i32 @main(i32 %argc, ptr %argv) {
entry:
  %has_arg = icmp sge i32 %argc, 2
  br i1 %has_arg, label %open_file, label %bad_usage

bad_usage:
  %u = call i32 (ptr, ...) @printf(ptr @fmt_usage)
  ret i32 5

open_file:
  %p_arg1 = getelementptr inbounds ptr, ptr %argv, i64 1
  %path   = load ptr, ptr %p_arg1, align 8
  %fd     = call i32 (ptr, i32, ...) @open(ptr %path, i32 0)
  %fd_ok  = icmp sge i32 %fd, 0
  br i1 %fd_ok, label %read_loop, label %io_err

read_loop:
  %total = phi i64 [ 0, %open_file ], [ %total_next, %read_more ]
  %rem   = sub i64 2200000, %total
  %can_r = icmp ugt i64 %rem, 0
  br i1 %can_r, label %do_read, label %close_file

do_read:
  %dst_p = getelementptr inbounds [2200000 x i8], ptr @file_buf, i64 0, i64 %total
  %nread = call i64 @read(i32 %fd, ptr %dst_p, i64 %rem)
  %got   = icmp sgt i64 %nread, 0
  br i1 %got, label %read_more, label %close_file

read_more:
  %total_next = add i64 %total, %nread
  br label %read_loop

close_file:
  %cl = call i32 @close(i32 %fd)
  %rcpt  = alloca [32 x i8], align 32
  %hex   = alloca [65 x i8], align 16
  %steps = alloca i32, align 4
  %nodes = alloca i32, align 4

  %st = call i32 @if_verify_mir_buffer(ptr @file_buf, i64 %total, ptr %rcpt, ptr %steps, ptr %nodes)
  %want_cert = icmp sge i32 %argc, 3
  %st_ok = icmp eq i32 %st, 0
  %do_cert = and i1 %want_cert, %st_ok
  br i1 %do_cert, label %export_cert, label %hex_loop

export_cert:
  %clen = call i64 @if_export_cert(ptr @cert_out, i64 2400000)
  %has_c = icmp ugt i64 %clen, 0
  br i1 %has_c, label %write_cert_f, label %hex_loop

write_cert_f:
  %p_arg2 = getelementptr inbounds ptr, ptr %argv, i64 2
  %cpath  = load ptr, ptr %p_arg2, align 8
  ; O_WRONLY|O_CREAT|O_TRUNC on macOS = 0x0601 (1537), mode 0644 (420)
  %cfd = call i32 (ptr, i32, ...) @open(ptr %cpath, i32 1537, i32 420)
  %cfd_ok = icmp sge i32 %cfd, 0
  br i1 %cfd_ok, label %do_write_cert, label %hex_loop

do_write_cert:
  %nw = call i64 @write(i32 %cfd, ptr @cert_out, i64 %clen)
  %ccl = call i32 @close(i32 %cfd)
  br label %hex_loop

hex_loop:
  %i = phi i64 [ 0, %close_file ], [ 0, %export_cert ], [ 0, %write_cert_f ], [ 0, %do_write_cert ], [ %i_next, %hex_loop ]
  %bp = getelementptr inbounds [32 x i8], ptr %rcpt, i64 0, i64 %i
  %bv = load i8, ptr %bp, align 1
  %b32 = zext i8 %bv to i64
  %hi_n = lshr i64 %b32, 4
  %lo_n = and i64 %b32, 15
  %hp_hi = getelementptr inbounds [17 x i8], ptr @hex_chars, i64 0, i64 %hi_n
  %hp_lo = getelementptr inbounds [17 x i8], ptr @hex_chars, i64 0, i64 %lo_n
  %ch_hi = load i8, ptr %hp_hi, align 1
  %ch_lo = load i8, ptr %hp_lo, align 1
  %o0 = shl i64 %i, 1
  %o1 = or i64 %o0, 1
  %dp0 = getelementptr inbounds [65 x i8], ptr %hex, i64 0, i64 %o0
  %dp1 = getelementptr inbounds [65 x i8], ptr %hex, i64 0, i64 %o1
  store i8 %ch_hi, ptr %dp0, align 1
  store i8 %ch_lo, ptr %dp1, align 1
  %i_next = add nuw nsw i64 %i, 1
  %done_h = icmp eq i64 %i_next, 32
  br i1 %done_h, label %print_res, label %hex_loop

print_res:
  %nul_p = getelementptr inbounds [65 x i8], ptr %hex, i64 0, i64 64
  store i8 0, ptr %nul_p, align 1
  %sv = load i32, ptr %steps, align 4
  %nv = load i32, ptr %nodes, align 4
  %pr = call i32 (ptr, ...) @printf(ptr @fmt_out, i32 %st, i32 %sv, i32 %nv, ptr %hex)
  ret i32 %st

io_err:
  ret i32 5
}
