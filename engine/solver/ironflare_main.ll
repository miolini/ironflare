; IronFlare Native Core CLI Binary (Pure LLVM IR)
;
; Modes:
;   Single unit: ironflare-core <ifmr> [cert_out.ifcert]
;     Output: STATUS=<0..4> STEPS=<n> NODES=<n> RECEIPT=<64-hex-sha256>
;   Batch crate: ironflare-core --batch <ifmr_0> <ifmr_1> ... <ifmr_k>
;     Output: UNIT=<i> STATUS=<0..4> STEPS=<n> NODES=<n> RECEIPT=<64-hex-sha256>
;     (Verifies all N functions in a single zero-heap process invocation!)

declare i32  @open(ptr nocapture readonly, i32, ...)
declare i64  @read(i32, ptr nocapture, i64)
declare i32  @close(i32)
declare ptr  @fopen(ptr nocapture readonly, ptr nocapture readonly)
declare i64  @fwrite(ptr nocapture readonly, i64, i64, ptr nocapture)
declare i32  @fclose(ptr nocapture)
declare i32  @printf(ptr nocapture readonly, ...)
declare i32  @if_verify_mir_buffer(ptr, i64, ptr, ptr, ptr)
declare i64  @if_export_cert(ptr, i64)

@file_buf   = internal global [2200000 x i8] zeroinitializer, align 64
@cert_out   = internal global [2400000 x i8] zeroinitializer, align 64
@mode_wb    = private unnamed_addr constant [3 x i8] c"wb\00"
@hex_chars  = private unnamed_addr constant [17 x i8] c"0123456789abcdef\00"
@fmt_out    = private unnamed_addr constant [42 x i8] c"STATUS=%d STEPS=%d NODES=%d RECEIPT=%s\0A\00\00\00"
@fmt_batch  = private unnamed_addr constant [50 x i8] c"UNIT=%d STATUS=%d STEPS=%d NODES=%d RECEIPT=%s\0A\00\00\00"
@fmt_usage  = private unnamed_addr constant [48 x i8] c"usage: ironflare-core [--batch] <ifmr...>\0A\00\00\00\00\00\00"

define internal void @bytes_to_hex32(ptr nocapture readonly %in32, ptr nocapture writeonly %out65) {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %i_next, %loop ]
  %bp = getelementptr inbounds i8, ptr %in32, i64 %i
  %bv = load i8, ptr %bp, align 1
  %b64 = zext i8 %bv to i64
  %hn = lshr i64 %b64, 4
  %ln = and i64 %b64, 15
  %hp0 = getelementptr inbounds [17 x i8], ptr @hex_chars, i64 0, i64 %hn
  %hp1 = getelementptr inbounds [17 x i8], ptr @hex_chars, i64 0, i64 %ln
  %ch0 = load i8, ptr %hp0, align 1
  %ch1 = load i8, ptr %hp1, align 1
  %o0 = shl i64 %i, 1
  %o1 = or i64 %o0, 1
  %dp0 = getelementptr inbounds i8, ptr %out65, i64 %o0
  %dp1 = getelementptr inbounds i8, ptr %out65, i64 %o1
  store i8 %ch0, ptr %dp0, align 1
  store i8 %ch1, ptr %dp1, align 1
  %i_next = add nuw nsw i64 %i, 1
  %done = icmp eq i64 %i_next, 32
  br i1 %done, label %finish, label %loop
finish:
  %np = getelementptr inbounds i8, ptr %out65, i64 64
  store i8 0, ptr %np, align 1
  ret void
}

define internal i32 @verify_one_file(ptr %path, ptr %cert_path, i32 %batch_idx) {
entry:
  %fd = call i32 (ptr, i32, ...) @open(ptr %path, i32 0)
  %fd_ok = icmp sge i32 %fd, 0
  br i1 %fd_ok, label %read_loop, label %io_err

read_loop:
  %total = phi i64 [ 0, %entry ], [ %total_next, %read_more ]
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
  %has_cp = icmp ne ptr %cert_path, null
  %st_ok  = icmp eq i32 %st, 0
  %do_c   = and i1 %has_cp, %st_ok
  br i1 %do_c, label %export_cert, label %emit

export_cert:
  %clen = call i64 @if_export_cert(ptr @cert_out, i64 2400000)
  %has_c = icmp ugt i64 %clen, 0
  br i1 %has_c, label %write_cert_f, label %emit

write_cert_f:
  %cfp = call ptr @fopen(ptr %cert_path, ptr @mode_wb)
  %cfp_ok = icmp ne ptr %cfp, null
  br i1 %cfp_ok, label %do_write_cert, label %emit

do_write_cert:
  %nw = call i64 @fwrite(ptr @cert_out, i64 1, i64 %clen, ptr %cfp)
  %ccl = call i32 @fclose(ptr %cfp)
  br label %emit

emit:
  call void @bytes_to_hex32(ptr %rcpt, ptr %hex)
  %sv = load i32, ptr %steps, align 4
  %nv = load i32, ptr %nodes, align 4
  %is_batch = icmp sge i32 %batch_idx, 0
  br i1 %is_batch, label %print_b, label %print_s

print_b:
  %pb = call i32 (ptr, ...) @printf(ptr @fmt_batch, i32 %batch_idx, i32 %st, i32 %sv, i32 %nv, ptr %hex)
  ret i32 %st

print_s:
  %ps = call i32 (ptr, ...) @printf(ptr @fmt_out, i32 %st, i32 %sv, i32 %nv, ptr %hex)
  ret i32 %st

io_err:
  ret i32 5
}

define i32 @main(i32 %argc, ptr %argv) {
entry:
  %has_arg = icmp sge i32 %argc, 2
  br i1 %has_arg, label %check_mode, label %bad_usage

bad_usage:
  %u = call i32 (ptr, ...) @printf(ptr @fmt_usage)
  ret i32 5

check_mode:
  %p_arg1 = getelementptr inbounds ptr, ptr %argv, i64 1
  %arg1   = load ptr, ptr %p_arg1, align 8
  %c0     = load i8, ptr %arg1, align 1
  %d0     = icmp eq i8 %c0, 45 ; '-'
  br i1 %d0, label %check_dash2, label %single_mode

check_dash2:
  %p_c1   = getelementptr inbounds i8, ptr %arg1, i64 1
  %c1     = load i8, ptr %p_c1, align 1
  %d1     = icmp eq i8 %c1, 45 ; '-'
  br i1 %d1, label %batch_init, label %single_mode

single_mode:
  %has_cert = icmp sge i32 %argc, 3
  br i1 %has_cert, label %single_with_cert, label %single_no_cert

single_with_cert:
  %p_arg2 = getelementptr inbounds ptr, ptr %argv, i64 2
  %arg2   = load ptr, ptr %p_arg2, align 8
  %rc_wc  = call i32 @verify_one_file(ptr %arg1, ptr %arg2, i32 -1)
  ret i32 %rc_wc

single_no_cert:
  %rc_nc = call i32 @verify_one_file(ptr %arg1, ptr null, i32 -1)
  ret i32 %rc_nc

batch_init:
  %has_files = icmp sge i32 %argc, 3
  br i1 %has_files, label %batch_loop, label %bad_usage

batch_loop:
  %bi = phi i32 [ 2, %batch_init ], [ %bi_next, %batch_loop ]
  %worst = phi i32 [ 0, %batch_init ], [ %worst_next, %batch_loop ]
  %bidx64 = zext i32 %bi to i64
  %p_f = getelementptr inbounds ptr, ptr %argv, i64 %bidx64
  %fpath = load ptr, ptr %p_f, align 8
  %uidx = sub i32 %bi, 2
  %st_i = call i32 @verify_one_file(ptr %fpath, ptr null, i32 %uidx)
  %gt = icmp sgt i32 %st_i, %worst
  %worst_next = select i1 %gt, i32 %st_i, i32 %worst
  %bi_next = add nuw nsw i32 %bi, 1
  %b_done = icmp eq i32 %bi_next, %argc
  br i1 %b_done, label %batch_ret, label %batch_loop

batch_ret:
  ret i32 %worst_next
}
