; IronFlare Native Pure-LLVM-IR Receipt Schema v3 Emitter & Ring-0 SHA-256 Utility
;
; Links directly with Ring-0 `sha256.o` — zero jq/shasum subprocess overhead, zero heap allocation.
;
; Modes:
;   1. ironflare-receipt --sha256-file <path>
;      Prints 64-char hex FIPS 180-4 SHA-256 digest using Ring-0 @if_sha256.
;   2. ironflare-receipt --emit <verdict> <profile> <crate_name> <crate_root> <panic>
;        <ovchk_bool> <proof_sha> <spec_closure_json> <mir_insts> <proof_steps>
;        <arena_nodes> <scope_json> <inputs_json> <units_json>
;      Emits canonical Receipt Schema v3 JSON directly to stdout in < 1 ms.

declare i32  @open(ptr nocapture readonly, i32, ...)
declare i64  @read(i32, ptr nocapture, i64)
declare i32  @close(i32)
declare i64  @strlen(ptr nocapture readonly)
declare i32  @printf(ptr nocapture readonly, ...)
declare void @if_sha256(ptr nocapture readonly, i64, ptr nocapture writeonly)

@io_buf    = internal global [1048576 x i8] zeroinitializer, align 64
@hex_chars = private unnamed_addr constant [17 x i8] c"0123456789abcdef\00"
@fmt_sha   = private unnamed_addr constant [4 x i8] c"%s\0A\00"
@fmt_rcpt  = private unnamed_addr constant [504 x i8] c"{\0A  \22schema_version\22: 3,\0A  \22engine\22: \22ironflare-llvm-mlir\22,\0A  \22version\22: \220.2.0-ironflare\22,\0A  \22verdict\22: \22%s\22,\0A  \22profile\22: \22%s\22,\0A  \22scope\22: %s,\0A  \22compilation\22: {\22crate_name\22: \22%s\22, \22crate_root\22: \22%s\22, \22overflow_checks\22: %s, \22panic\22: \22%s\22},\0A  \22inputs_sha256\22: %s,\0A  \22proof_receipt_sha256\22: \22%s\22,\0A  \22spec_closure_sha256\22: %s,\0A  \22excluded_items\22: [],\0A  \22assumptions\22: [\22rustc host compilation outside Ring-0 kernel\22],\0A  \22units\22: %s,\0A  \22metrics\22: {\22mir_insts\22: %s, \22proof_steps\22: %s, \22arena_nodes\22: %s}\0A}\0A\00"

define internal i32 @do_sha256_buf(ptr %data, i64 %len) {
entry:
  %dig = alloca [32 x i8], align 32
  %hex = alloca [65 x i8], align 16
  call void @if_sha256(ptr %data, i64 %len, ptr %dig)
  br label %hloop

hloop:
  %i = phi i64 [ 0, %entry ], [ %i_n, %hloop ]
  %bp = getelementptr inbounds [32 x i8], ptr %dig, i64 0, i64 %i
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
  %dp0 = getelementptr inbounds [65 x i8], ptr %hex, i64 0, i64 %o0
  %dp1 = getelementptr inbounds [65 x i8], ptr %hex, i64 0, i64 %o1
  store i8 %ch0, ptr %dp0, align 1
  store i8 %ch1, ptr %dp1, align 1
  %i_n = add nuw nsw i64 %i, 1
  %done = icmp eq i64 %i_n, 32
  br i1 %done, label %out, label %hloop

out:
  %np = getelementptr inbounds [65 x i8], ptr %hex, i64 0, i64 64
  store i8 0, ptr %np, align 1
  %p = call i32 (ptr, ...) @printf(ptr @fmt_sha, ptr %hex)
  ret i32 0
}

define internal i32 @do_sha256_file(ptr %path) {
entry:
  %fd = call i32 (ptr, i32, ...) @open(ptr %path, i32 0)
  %ok = icmp sge i32 %fd, 0
  br i1 %ok, label %rloop, label %err

rloop:
  %tot = phi i64 [ 0, %entry ], [ %tot_n, %rmore ]
  %rem = sub i64 1048576, %tot
  %can = icmp ugt i64 %rem, 0
  br i1 %can, label %rd, label %done_r

rd:
  %dp = getelementptr inbounds [1048576 x i8], ptr @io_buf, i64 0, i64 %tot
  %nr = call i64 @read(i32 %fd, ptr %dp, i64 %rem)
  %got = icmp sgt i64 %nr, 0
  br i1 %got, label %rmore, label %done_r

rmore:
  %tot_n = add i64 %tot, %nr
  br label %rloop

done_r:
  %cl = call i32 @close(i32 %fd)
  %rc = call i32 @do_sha256_buf(ptr @io_buf, i64 %tot)
  ret i32 %rc

err:
  ret i32 1
}

define i32 @main(i32 %argc, ptr %argv) {
entry:
  %ok3 = icmp sge i32 %argc, 3
  br i1 %ok3, label %chk, label %err

chk:
  %p1 = getelementptr inbounds ptr, ptr %argv, i64 1
  %a1 = load ptr, ptr %p1, align 8
  %p_c2 = getelementptr inbounds i8, ptr %a1, i64 2
  %c2 = load i8, ptr %p_c2, align 1
  ; "--sha256-file" / "--sha256-str" has 's' (115) at index 2; "--emit" has 'e' (101)
  %is_sha = icmp eq i8 %c2, 115
  br i1 %is_sha, label %sha_dispatch, label %chk_emit

sha_dispatch:
  %p2 = getelementptr inbounds ptr, ptr %argv, i64 2
  %a2 = load ptr, ptr %p2, align 8
  ; index 9 is 'f' (102) for "--sha256-file" vs 's' (115) for "--sha256-str"
  %p_c9 = getelementptr inbounds i8, ptr %a1, i64 9
  %c9   = load i8, ptr %p_c9, align 1
  %is_str = icmp eq i8 %c9, 115
  br i1 %is_str, label %sha_str_mode, label %sha_file_mode

sha_str_mode:
  %slen = call i64 @strlen(ptr %a2)
  %rcs  = call i32 @do_sha256_buf(ptr %a2, i64 %slen)
  ret i32 %rcs

sha_file_mode:
  %rcf = call i32 @do_sha256_file(ptr %a2)
  ret i32 %rcf

chk_emit:
  %ok16 = icmp sge i32 %argc, 16
  br i1 %ok16, label %emit_mode, label %err

emit_mode:
  %pa2  = getelementptr inbounds ptr, ptr %argv, i64 2  ; verdict
  %pa3  = getelementptr inbounds ptr, ptr %argv, i64 3  ; profile
  %pa4  = getelementptr inbounds ptr, ptr %argv, i64 4  ; crate_name
  %pa5  = getelementptr inbounds ptr, ptr %argv, i64 5  ; crate_root
  %pa6  = getelementptr inbounds ptr, ptr %argv, i64 6  ; panic
  %pa7  = getelementptr inbounds ptr, ptr %argv, i64 7  ; ovchk_bool
  %pa8  = getelementptr inbounds ptr, ptr %argv, i64 8  ; proof_sha
  %pa9  = getelementptr inbounds ptr, ptr %argv, i64 9  ; spec_closure_json
  %pa10 = getelementptr inbounds ptr, ptr %argv, i64 10 ; mir_insts
  %pa11 = getelementptr inbounds ptr, ptr %argv, i64 11 ; proof_steps
  %pa12 = getelementptr inbounds ptr, ptr %argv, i64 12 ; arena_nodes
  %pa13 = getelementptr inbounds ptr, ptr %argv, i64 13 ; scope_json
  %pa14 = getelementptr inbounds ptr, ptr %argv, i64 14 ; inputs_json
  %pa15 = getelementptr inbounds ptr, ptr %argv, i64 15 ; units_json

  %v2  = load ptr, ptr %pa2,  align 8
  %v3  = load ptr, ptr %pa3,  align 8
  %v4  = load ptr, ptr %pa4,  align 8
  %v5  = load ptr, ptr %pa5,  align 8
  %v6  = load ptr, ptr %pa6,  align 8
  %v7  = load ptr, ptr %pa7,  align 8
  %v8  = load ptr, ptr %pa8,  align 8
  %v9  = load ptr, ptr %pa9,  align 8
  %v10 = load ptr, ptr %pa10, align 8
  %v11 = load ptr, ptr %pa11, align 8
  %v12 = load ptr, ptr %pa12, align 8
  %v13 = load ptr, ptr %pa13, align 8
  %v14 = load ptr, ptr %pa14, align 8
  %v15 = load ptr, ptr %pa15, align 8

  %pr = call i32 (ptr, ...) @printf(
      ptr @fmt_rcpt,
      ptr %v2, ptr %v3, ptr %v13,
      ptr %v4, ptr %v5, ptr %v7, ptr %v6,
      ptr %v14, ptr %v8, ptr %v9,
      ptr %v15, ptr %v10, ptr %v11, ptr %v12)
  ret i32 0

err:
  ret i32 1
}
