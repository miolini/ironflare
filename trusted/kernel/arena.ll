; IronFlare Ring-0 TCB: Zero-Allocation Flat SoA Arena & Hash-Consed DAG Term Pool
;
; Properties:
;   - Pure LLVM IR (.ll), zero external dependencies, zero dynamic heap allocation.
;   - Structure-of-Arrays (SoA) layout with 64-byte cache-line alignment.
;   - Dense 32-bit i32 term handles (0..65535), O(1) structural equality.
;   - Open-addressing hash-consing table (131072 slots, <= 50% load factor).
;   - Total static memory footprint: 1.25 MiB (1,310,720 bytes).
;   - Fail-closed: returns -1 on arena capacity overflow, -2 on hash table probe exhaustion.

; Capacity constants:
;   CAP    = 65536   (2^16)
;   HT_CAP = 131072  (2^17)
;   HT_MASK = 131071 (2^17 - 1)

@if_node_op    = internal global [65536 x i8] zeroinitializer, align 64
@if_node_bits  = internal global [65536 x i8] zeroinitializer, align 64
@if_node_flags = internal global [65536 x i16] zeroinitializer, align 64
@if_node_lhs   = internal global [65536 x i32] zeroinitializer, align 64
@if_node_rhs   = internal global [65536 x i32] zeroinitializer, align 64
@if_ht_slots   = internal global [131072 x i32] zeroinitializer, align 64
@if_arena_len  = internal global i32 0, align 64

declare void @llvm.memset.p0.i64(ptr nocapture writeonly, i8, i64, i1 immarg) #0

; Reset the arena and hash table in O(HT_CAP) using vectorized memset.
define void @if_arena_reset() #1 {
entry:
  store i32 0, ptr @if_arena_len, align 64
  call void @llvm.memset.p0.i64(ptr align 64 @if_ht_slots, i8 0, i64 524288, i1 false)
  ret void
}

; Return current number of interned terms in the arena.
define i32 @if_arena_count() #2 {
entry:
  %n = load i32, ptr @if_arena_len, align 64
  ret i32 %n
}

; Return fixed capacity of the Ring-0 arena.
define i32 @if_arena_capacity() #3 {
entry:
  ret i32 65536
}

; Deterministic 64-bit SplitMix-style avalanche hash for (op, bits, flags, lhs, rhs).
define internal i32 @if_term_hash(i8 %op, i8 %bits, i16 %flags, i32 %lhs, i32 %rhs) #3 {
entry:
  ; Pack (op, bits, flags) into lower 32 bits of key0, lhs into upper 32 bits.
  %op32    = zext i8 %op to i32
  %bits32  = zext i8 %bits to i32
  %bits_s  = shl i32 %bits32, 8
  %flags32 = zext i16 %flags to i32
  %flags_s = shl i32 %flags32, 16
  %hdr0    = or i32 %op32, %bits_s
  %hdr     = or i32 %hdr0, %flags_s

  %hdr64   = zext i32 %hdr to i64
  %lhs64   = zext i32 %lhs to i64
  %lhs_s   = shl i64 %lhs64, 32
  %k0      = or i64 %hdr64, %lhs_s

  %rhs64   = zext i32 %rhs to i64
  %k1      = mul i64 %rhs64, -7046029254386353131 ; 0x9e3779b97f4a7c15
  %h0      = xor i64 %k0, %k1

  ; Avalanche mix (SplitMix64 finalizer)
  %h1_s    = lshr i64 %h0, 30
  %h1_x    = xor i64 %h0, %h1_s
  %h1      = mul i64 %h1_x, -4658895280553007687  ; 0xbf58476d1ce4e5b9
  %h2_s    = lshr i64 %h1, 27
  %h2_x    = xor i64 %h1, %h2_s
  %h2      = mul i64 %h2_x, -7723592293110705685  ; 0x94d049bb133111eb
  %h3_s    = lshr i64 %h2, 31
  %h3      = xor i64 %h2, %h3_s

  %trunc   = trunc i64 %h3 to i32
  %masked  = and i32 %trunc, 131071
  ret i32 %masked
}

; Intern a term into the hash-consed SoA DAG pool.
; Returns:
;   >= 0 : dense i32 term handle
;   -1   : fail-closed arena overflow (capacity 65536 reached)
;   -2   : fail-closed hash table probe exhaustion
define i32 @if_term_intern(i8 %op, i8 %bits, i16 %flags, i32 %lhs, i32 %rhs) #1 {
entry:
  %start_slot = call i32 @if_term_hash(i8 %op, i8 %bits, i16 %flags, i32 %lhs, i32 %rhs)
  br label %probe

probe:
  %slot  = phi i32 [ %start_slot, %entry ], [ %next_slot, %probe_next ]
  %steps = phi i32 [ 0, %entry ], [ %next_steps, %probe_next ]

  %exhausted = icmp uge i32 %steps, 131072
  br i1 %exhausted, label %err_ht_full, label %check_slot

check_slot:
  %slot_idx = zext i32 %slot to i64
  %ht_ptr   = getelementptr inbounds [131072 x i32], ptr @if_ht_slots, i64 0, i64 %slot_idx
  %entry_v  = load i32, ptr %ht_ptr, align 4
  %is_empty = icmp eq i32 %entry_v, 0
  br i1 %is_empty, label %insert_new, label %compare_existing

compare_existing:
  %cand_id  = sub i32 %entry_v, 1
  %cand_idx = zext i32 %cand_id to i64

  %p_op     = getelementptr inbounds [65536 x i8], ptr @if_node_op, i64 0, i64 %cand_idx
  %v_op     = load i8, ptr %p_op, align 1
  %eq_op    = icmp eq i8 %v_op, %op
  br i1 %eq_op, label %cmp_bits, label %probe_next

cmp_bits:
  %p_bits   = getelementptr inbounds [65536 x i8], ptr @if_node_bits, i64 0, i64 %cand_idx
  %v_bits   = load i8, ptr %p_bits, align 1
  %eq_bits  = icmp eq i8 %v_bits, %bits
  br i1 %eq_bits, label %cmp_flags, label %probe_next

cmp_flags:
  %p_flags  = getelementptr inbounds [65536 x i16], ptr @if_node_flags, i64 0, i64 %cand_idx
  %v_flags  = load i16, ptr %p_flags, align 2
  %eq_flags = icmp eq i16 %v_flags, %flags
  br i1 %eq_flags, label %cmp_lhs, label %probe_next

cmp_lhs:
  %p_lhs    = getelementptr inbounds [65536 x i32], ptr @if_node_lhs, i64 0, i64 %cand_idx
  %v_lhs    = load i32, ptr %p_lhs, align 4
  %eq_lhs   = icmp eq i32 %v_lhs, %lhs
  br i1 %eq_lhs, label %cmp_rhs, label %probe_next

cmp_rhs:
  %p_rhs    = getelementptr inbounds [65536 x i32], ptr @if_node_rhs, i64 0, i64 %cand_idx
  %v_rhs    = load i32, ptr %p_rhs, align 4
  %eq_rhs   = icmp eq i32 %v_rhs, %rhs
  br i1 %eq_rhs, label %found_existing, label %probe_next

found_existing:
  ret i32 %cand_id

probe_next:
  %inc_slot   = add i32 %slot, 1
  %next_slot  = and i32 %inc_slot, 131071
  %next_steps = add i32 %steps, 1
  br label %probe

insert_new:
  %cur_len  = load i32, ptr @if_arena_len, align 64
  %is_full  = icmp uge i32 %cur_len, 65536
  br i1 %is_full, label %err_overflow, label %do_insert

do_insert:
  %new_idx  = zext i32 %cur_len to i64

  %np_op    = getelementptr inbounds [65536 x i8], ptr @if_node_op, i64 0, i64 %new_idx
  store i8 %op, ptr %np_op, align 1

  %np_bits  = getelementptr inbounds [65536 x i8], ptr @if_node_bits, i64 0, i64 %new_idx
  store i8 %bits, ptr %np_bits, align 1

  %np_flags = getelementptr inbounds [65536 x i16], ptr @if_node_flags, i64 0, i64 %new_idx
  store i16 %flags, ptr %np_flags, align 2

  %np_lhs   = getelementptr inbounds [65536 x i32], ptr @if_node_lhs, i64 0, i64 %new_idx
  store i32 %lhs, ptr %np_lhs, align 4

  %np_rhs   = getelementptr inbounds [65536 x i32], ptr @if_node_rhs, i64 0, i64 %new_idx
  store i32 %rhs, ptr %np_rhs, align 4

  %stored_v = add i32 %cur_len, 1
  store i32 %stored_v, ptr %ht_ptr, align 4
  store i32 %stored_v, ptr @if_arena_len, align 64
  ret i32 %cur_len

err_overflow:
  ret i32 -1

err_ht_full:
  ret i32 -2
}

; Fail-closed accessors: return 0 if handle is out of allocated bounds.
define i8 @if_term_op(i32 %id) #2 {
entry:
  %len = load i32, ptr @if_arena_len, align 64
  %ok  = icmp ult i32 %id, %len
  br i1 %ok, label %valid, label %oob
valid:
  %idx = zext i32 %id to i64
  %ptr = getelementptr inbounds [65536 x i8], ptr @if_node_op, i64 0, i64 %idx
  %val = load i8, ptr %ptr, align 1
  ret i8 %val
oob:
  ret i8 0
}

define i8 @if_term_bits(i32 %id) #2 {
entry:
  %len = load i32, ptr @if_arena_len, align 64
  %ok  = icmp ult i32 %id, %len
  br i1 %ok, label %valid, label %oob
valid:
  %idx = zext i32 %id to i64
  %ptr = getelementptr inbounds [65536 x i8], ptr @if_node_bits, i64 0, i64 %idx
  %val = load i8, ptr %ptr, align 1
  ret i8 %val
oob:
  ret i8 0
}

define i16 @if_term_flags(i32 %id) #2 {
entry:
  %len = load i32, ptr @if_arena_len, align 64
  %ok  = icmp ult i32 %id, %len
  br i1 %ok, label %valid, label %oob
valid:
  %idx = zext i32 %id to i64
  %ptr = getelementptr inbounds [65536 x i16], ptr @if_node_flags, i64 0, i64 %idx
  %val = load i16, ptr %ptr, align 2
  ret i16 %val
oob:
  ret i16 0
}

define i32 @if_term_lhs(i32 %id) #2 {
entry:
  %len = load i32, ptr @if_arena_len, align 64
  %ok  = icmp ult i32 %id, %len
  br i1 %ok, label %valid, label %oob
valid:
  %idx = zext i32 %id to i64
  %ptr = getelementptr inbounds [65536 x i32], ptr @if_node_lhs, i64 0, i64 %idx
  %val = load i32, ptr %ptr, align 4
  ret i32 %val
oob:
  ret i32 0
}

define i32 @if_term_rhs(i32 %id) #2 {
entry:
  %len = load i32, ptr @if_arena_len, align 64
  %ok  = icmp ult i32 %id, %len
  br i1 %ok, label %valid, label %oob
valid:
  %idx = zext i32 %id to i64
  %ptr = getelementptr inbounds [65536 x i32], ptr @if_node_rhs, i64 0, i64 %idx
  %val = load i32, ptr %ptr, align 4
  ret i32 %val
oob:
  ret i32 0
}

; O(1) structural equality via hash-consed handle identity (fail-closed on OOB).
define i1 @if_term_eq(i32 %a, i32 %b) #2 {
entry:
  %len  = load i32, ptr @if_arena_len, align 64
  %a_ok = icmp ult i32 %a, %len
  %b_ok = icmp ult i32 %b, %len
  %both = and i1 %a_ok, %b_ok
  %same = icmp eq i32 %a, %b
  %res  = and i1 %both, %same
  ret i1 %res
}

attributes #0 = { nocallback nofree nounwind willreturn memory(argmem: write) }
attributes #1 = { nounwind }
attributes #2 = { nounwind readonly }
attributes #3 = { nounwind readnone }
