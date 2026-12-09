; IronFlare Ring-0 TCB: Deterministic FIPS 180-4 SHA-256 in Pure LLVM IR
;
; Properties:
;   - Zero external dependencies, zero dynamic heap allocation, nounwind.
;   - Uses hardware rotate (@llvm.fshr.i32) and byte-swap (@llvm.bswap.i32/i64).
;   - Provides streaming-capable state + one-shot @if_sha256(ptr data, i64 len, ptr out32).
;   - Deterministic byte-for-byte cryptographic binding for Verification Receipts (Schema v3).

@if_sha256_k = internal unnamed_addr constant [64 x i32] [
  i32 1116352408, i32 1899447441, i32 -1245643825, i32 -373957723,
  i32 961987163,  i32 1508970993, i32 -1841331548, i32 -1424204075,
  i32 -670586216, i32 310598401,  i32 607225278,   i32 1426881987,
  i32 1925078388, i32 -2132889090, i32 -1680079193, i32 -1046744716,
  i32 -459576895, i32 -272742522, i32 264347078,   i32 604807628,
  i32 770255983,  i32 1249150122, i32 1555081692,  i32 1996064986,
  i32 -1740746414, i32 -1473132947, i32 -1341970488, i32 -1084653625,
  i32 -958395405, i32 -710438585, i32 113926993,   i32 338241895,
  i32 666307205,  i32 773529912,  i32 1294757372,  i32 1396182291,
  i32 1695183700, i32 1986661051, i32 -2117940946, i32 -1838011259,
  i32 -1564481375, i32 -1474664885, i32 -1035236496, i32 -949202525,
  i32 -778901479, i32 -694614492, i32 -200395387,  i32 275423344,
  i32 430227734,  i32 506948616,  i32 659060556,   i32 883997877,
  i32 958139571,  i32 1322822218, i32 1537002063,  i32 1747873779,
  i32 1955562222, i32 2024104815, i32 -2067236844, i32 -1933114872,
  i32 -1866530822, i32 -1538233109, i32 -1090935817, i32 -965641998
], align 64

declare i32  @llvm.fshr.i32(i32, i32, i32) #0
declare i32  @llvm.bswap.i32(i32) #0
declare i64  @llvm.bswap.i64(i64) #0
declare void @llvm.memset.p0.i64(ptr nocapture writeonly, i8, i64, i1 immarg) #1
declare void @llvm.memcpy.p0.p0.i64(ptr noalias nocapture writeonly, ptr noalias nocapture readonly, i64, i1 immarg) #1

; Compress one 64-byte block into 8x i32 state array at %state.
define internal void @if_sha256_compress(ptr nocapture %state, ptr nocapture readonly %block) #2 {
entry:
  %w = alloca [64 x i32], align 64
  br label %load_w

load_w:
  %i = phi i64 [ 0, %entry ], [ %i_next, %load_w ]
  %b_off = shl i64 %i, 2
  %b_ptr = getelementptr inbounds i8, ptr %block, i64 %b_off
  %raw_be = load i32, ptr %b_ptr, align 1
  %word = call i32 @llvm.bswap.i32(i32 %raw_be)
  %w_ptr = getelementptr inbounds [64 x i32], ptr %w, i64 0, i64 %i
  store i32 %word, ptr %w_ptr, align 4
  %i_next = add nuw nsw i64 %i, 1
  %done_load = icmp eq i64 %i_next, 16
  br i1 %done_load, label %expand_w, label %load_w

expand_w:
  %j = phi i64 [ 16, %load_w ], [ %j_next, %expand_w ]
  %j_m15 = sub i64 %j, 15
  %j_m2  = sub i64 %j, 2
  %j_m16 = sub i64 %j, 16
  %j_m7  = sub i64 %j, 7

  %p_m15 = getelementptr inbounds [64 x i32], ptr %w, i64 0, i64 %j_m15
  %p_m2  = getelementptr inbounds [64 x i32], ptr %w, i64 0, i64 %j_m2
  %p_m16 = getelementptr inbounds [64 x i32], ptr %w, i64 0, i64 %j_m16
  %p_m7  = getelementptr inbounds [64 x i32], ptr %w, i64 0, i64 %j_m7

  %wm15 = load i32, ptr %p_m15, align 4
  %wm2  = load i32, ptr %p_m2, align 4
  %wm16 = load i32, ptr %p_m16, align 4
  %wm7  = load i32, ptr %p_m7, align 4

  ; s0 = rotr(wm15, 7) ^ rotr(wm15, 18) ^ (wm15 >> 3)
  %s0_a = call i32 @llvm.fshr.i32(i32 %wm15, i32 %wm15, i32 7)
  %s0_b = call i32 @llvm.fshr.i32(i32 %wm15, i32 %wm15, i32 18)
  %s0_c = lshr i32 %wm15, 3
  %s0_1 = xor i32 %s0_a, %s0_b
  %s0   = xor i32 %s0_1, %s0_c

  ; s1 = rotr(wm2, 17) ^ rotr(wm2, 19) ^ (wm2 >> 10)
  %s1_a = call i32 @llvm.fshr.i32(i32 %wm2, i32 %wm2, i32 17)
  %s1_b = call i32 @llvm.fshr.i32(i32 %wm2, i32 %wm2, i32 19)
  %s1_c = lshr i32 %wm2, 10
  %s1_1 = xor i32 %s1_a, %s1_b
  %s1   = xor i32 %s1_1, %s1_c

  %t0 = add i32 %wm16, %s0
  %t1 = add i32 %t0, %wm7
  %wj = add i32 %t1, %s1
  %p_j = getelementptr inbounds [64 x i32], ptr %w, i64 0, i64 %j
  store i32 %wj, ptr %p_j, align 4

  %j_next = add nuw nsw i64 %j, 1
  %done_exp = icmp eq i64 %j_next, 64
  br i1 %done_exp, label %init_rounds, label %expand_w

init_rounds:
  %p_h0 = getelementptr inbounds i32, ptr %state, i64 0
  %p_h1 = getelementptr inbounds i32, ptr %state, i64 1
  %p_h2 = getelementptr inbounds i32, ptr %state, i64 2
  %p_h3 = getelementptr inbounds i32, ptr %state, i64 3
  %p_h4 = getelementptr inbounds i32, ptr %state, i64 4
  %p_h5 = getelementptr inbounds i32, ptr %state, i64 5
  %p_h6 = getelementptr inbounds i32, ptr %state, i64 6
  %p_h7 = getelementptr inbounds i32, ptr %state, i64 7

  %h0 = load i32, ptr %p_h0, align 4
  %h1 = load i32, ptr %p_h1, align 4
  %h2 = load i32, ptr %p_h2, align 4
  %h3 = load i32, ptr %p_h3, align 4
  %h4 = load i32, ptr %p_h4, align 4
  %h5 = load i32, ptr %p_h5, align 4
  %h6 = load i32, ptr %p_h6, align 4
  %h7 = load i32, ptr %p_h7, align 4
  br label %round

round:
  %r = phi i64 [ 0, %init_rounds ], [ %r_next, %round ]
  %a = phi i32 [ %h0, %init_rounds ], [ %a_next, %round ]
  %b = phi i32 [ %h1, %init_rounds ], [ %a, %round ]
  %c = phi i32 [ %h2, %init_rounds ], [ %b, %round ]
  %d = phi i32 [ %h3, %init_rounds ], [ %c, %round ]
  %e = phi i32 [ %h4, %init_rounds ], [ %e_next, %round ]
  %f = phi i32 [ %h5, %init_rounds ], [ %e, %round ]
  %g = phi i32 [ %h6, %init_rounds ], [ %f, %round ]
  %h = phi i32 [ %h7, %init_rounds ], [ %g, %round ]

  ; S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
  %S1_a = call i32 @llvm.fshr.i32(i32 %e, i32 %e, i32 6)
  %S1_b = call i32 @llvm.fshr.i32(i32 %e, i32 %e, i32 11)
  %S1_c = call i32 @llvm.fshr.i32(i32 %e, i32 %e, i32 25)
  %S1_1 = xor i32 %S1_a, %S1_b
  %S1   = xor i32 %S1_1, %S1_c

  ; ch = (e & f) ^ ((~e) & g)
  %ef    = and i32 %e, %f
  %not_e = xor i32 %e, -1
  %neg_g = and i32 %not_e, %g
  %ch    = xor i32 %ef, %neg_g

  %kp = getelementptr inbounds [64 x i32], ptr @if_sha256_k, i64 0, i64 %r
  %kr = load i32, ptr %kp, align 4
  %wp = getelementptr inbounds [64 x i32], ptr %w, i64 0, i64 %r
  %wr = load i32, ptr %wp, align 4

  %temp1_0 = add i32 %h, %S1
  %temp1_1 = add i32 %temp1_0, %ch
  %temp1_2 = add i32 %temp1_1, %kr
  %temp1   = add i32 %temp1_2, %wr

  ; S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
  %S0_a = call i32 @llvm.fshr.i32(i32 %a, i32 %a, i32 2)
  %S0_b = call i32 @llvm.fshr.i32(i32 %a, i32 %a, i32 13)
  %S0_c = call i32 @llvm.fshr.i32(i32 %a, i32 %a, i32 22)
  %S0_1 = xor i32 %S0_a, %S0_b
  %S0   = xor i32 %S0_1, %S0_c

  ; maj = (a & b) ^ (a & c) ^ (b & c)
  %ab    = and i32 %a, %b
  %ac    = and i32 %a, %c
  %bc    = and i32 %b, %c
  %maj_1 = xor i32 %ab, %ac
  %maj   = xor i32 %maj_1, %bc

  %temp2  = add i32 %S0, %maj
  %e_next = add i32 %d, %temp1
  %a_next = add i32 %temp1, %temp2

  %r_next = add nuw nsw i64 %r, 1
  %done_r = icmp eq i64 %r_next, 64
  br i1 %done_r, label %finish, label %round

finish:
  %nh0 = add i32 %h0, %a_next
  %nh1 = add i32 %h1, %a
  %nh2 = add i32 %h2, %b
  %nh3 = add i32 %h3, %c
  %nh4 = add i32 %h4, %e_next
  %nh5 = add i32 %h5, %e
  %nh6 = add i32 %h6, %f
  %nh7 = add i32 %h7, %g

  store i32 %nh0, ptr %p_h0, align 4
  store i32 %nh1, ptr %p_h1, align 4
  store i32 %nh2, ptr %p_h2, align 4
  store i32 %nh3, ptr %p_h3, align 4
  store i32 %nh4, ptr %p_h4, align 4
  store i32 %nh5, ptr %p_h5, align 4
  store i32 %nh6, ptr %p_h6, align 4
  store i32 %nh7, ptr %p_h7, align 4
  ret void
}

; One-shot SHA-256 over %data[0..%len), writing 32-byte digest into %out32.
define void @if_sha256(ptr nocapture readonly %data, i64 %len, ptr nocapture writeonly %out32) #2 {
entry:
  %state = alloca [8 x i32], align 32
  %pad   = alloca [64 x i8], align 64

  ; Standard FIPS 180-4 initial hash values
  %s0 = getelementptr inbounds [8 x i32], ptr %state, i64 0, i64 0
  %s1 = getelementptr inbounds [8 x i32], ptr %state, i64 0, i64 1
  %s2 = getelementptr inbounds [8 x i32], ptr %state, i64 0, i64 2
  %s3 = getelementptr inbounds [8 x i32], ptr %state, i64 0, i64 3
  %s4 = getelementptr inbounds [8 x i32], ptr %state, i64 0, i64 4
  %s5 = getelementptr inbounds [8 x i32], ptr %state, i64 0, i64 5
  %s6 = getelementptr inbounds [8 x i32], ptr %state, i64 0, i64 6
  %s7 = getelementptr inbounds [8 x i32], ptr %state, i64 0, i64 7

  store i32 1779033703,  ptr %s0, align 4 ; 0x6a09e667
  store i32 -1150833019, ptr %s1, align 4 ; 0xbb67ae85
  store i32 1013904242,  ptr %s2, align 4 ; 0x3c6ef372
  store i32 -1521486534, ptr %s3, align 4 ; 0xa54ff53a
  store i32 1359893119,  ptr %s4, align 4 ; 0x510e527f
  store i32 -1694144372, ptr %s5, align 4 ; 0x9b05688c
  store i32 528734635,   ptr %s6, align 4 ; 0x1f83d9ab
  store i32 1541459225,  ptr %s7, align 4 ; 0x5be0cd19

  br label %full_blocks

full_blocks:
  %off = phi i64 [ 0, %entry ], [ %off_next, %compress_full ]
  %rem = sub i64 %len, %off
  %has_block = icmp uge i64 %rem, 64
  br i1 %has_block, label %compress_full, label %final_pad

compress_full:
  %blk_ptr = getelementptr inbounds i8, ptr %data, i64 %off
  call void @if_sha256_compress(ptr %state, ptr %blk_ptr)
  %off_next = add i64 %off, 64
  br label %full_blocks

final_pad:
  call void @llvm.memset.p0.i64(ptr align 64 %pad, i8 0, i64 64, i1 false)
  %has_rem = icmp ne i64 %rem, 0
  br i1 %has_rem, label %copy_rem, label %append_0x80

copy_rem:
  %tail_ptr = getelementptr inbounds i8, ptr %data, i64 %off
  call void @llvm.memcpy.p0.p0.i64(ptr align 64 %pad, ptr align 1 %tail_ptr, i64 %rem, i1 false)
  br label %append_0x80

append_0x80:
  %p80 = getelementptr inbounds [64 x i8], ptr %pad, i64 0, i64 %rem
  store i8 -128, ptr %p80, align 1 ; 0x80

  %need_extra = icmp uge i64 %rem, 56
  br i1 %need_extra, label %extra_block, label %write_len

extra_block:
  call void @if_sha256_compress(ptr %state, ptr %pad)
  call void @llvm.memset.p0.i64(ptr align 64 %pad, i8 0, i64 64, i1 false)
  br label %write_len

write_len:
  %bit_len = shl i64 %len, 3
  %bit_len_be = call i64 @llvm.bswap.i64(i64 %bit_len)
  %len_ptr = getelementptr inbounds [64 x i8], ptr %pad, i64 0, i64 56
  store i64 %bit_len_be, ptr %len_ptr, align 8
  call void @if_sha256_compress(ptr %state, ptr %pad)
  br label %emit_digest

emit_digest:
  %k = phi i64 [ 0, %write_len ], [ %k_next, %emit_digest ]
  %st_p = getelementptr inbounds [8 x i32], ptr %state, i64 0, i64 %k
  %st_v = load i32, ptr %st_p, align 4
  %st_be = call i32 @llvm.bswap.i32(i32 %st_v)
  %out_off = shl i64 %k, 2
  %out_p = getelementptr inbounds i8, ptr %out32, i64 %out_off
  store i32 %st_be, ptr %out_p, align 1
  %k_next = add nuw nsw i64 %k, 1
  %done_emit = icmp eq i64 %k_next, 8
  br i1 %done_emit, label %ret_done, label %emit_digest

ret_done:
  ret void
}

attributes #0 = { nocallback nofree nosync nounwind speculatable willreturn memory(none) }
attributes #1 = { nocallback nofree nounwind willreturn memory(argmem: readwrite) }
attributes #2 = { nounwind }
