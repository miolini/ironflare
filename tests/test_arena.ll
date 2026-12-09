; IronFlare Ring-0 Arena Unit Test & Full-Capacity Stress Test (Pure LLVM IR)
; Exit codes:
;   0  = All tests passed
;   1..12 = Specific failing assertion code

declare void @if_arena_reset()
declare i32  @if_arena_count()
declare i32  @if_arena_capacity()
declare i32  @if_term_intern(i8, i8, i16, i32, i32)
declare i8   @if_term_op(i32)
declare i8   @if_term_bits(i32)
declare i16  @if_term_flags(i32)
declare i32  @if_term_lhs(i32)
declare i32  @if_term_rhs(i32)
declare i1   @if_term_eq(i32, i32)

define i32 @main() {
entry:
  call void @if_arena_reset()

  ; Test 1: Initial count == 0 and capacity == 65536
  %c0 = call i32 @if_arena_count()
  %ok1a = icmp eq i32 %c0, 0
  br i1 %ok1a, label %t1b, label %fail1

t1b:
  %cap = call i32 @if_arena_capacity()
  %ok1b = icmp eq i32 %cap, 65536
  br i1 %ok1b, label %t2, label %fail1

; Test 2: Intern two distinct constants and verify handles (0, 1)
t2:
  %h0 = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 42, i32 0)
  %ok2a = icmp eq i32 %h0, 0
  br i1 %ok2a, label %t2b, label %fail2

t2b:
  %h1 = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 99, i32 0)
  %ok2b = icmp eq i32 %h1, 1
  br i1 %ok2b, label %t3, label %fail2

; Test 3: Hash-consing deduplication (interning same term returns existing handle, count unchanged)
t3:
  %h0_dup = call i32 @if_term_intern(i8 1, i8 64, i16 0, i32 42, i32 0)
  %ok3a = icmp eq i32 %h0_dup, %h0
  br i1 %ok3a, label %t3b, label %fail3

t3b:
  %c_after_dup = call i32 @if_arena_count()
  %ok3b = icmp eq i32 %c_after_dup, 2
  br i1 %ok3b, label %t4, label %fail3

; Test 4: Intern compound binary node Add(h0, h1) with flags=7 and verify field readback
t4:
  %h_add = call i32 @if_term_intern(i8 10, i8 64, i16 7, i32 %h0, i32 %h1)
  %ok4a = icmp eq i32 %h_add, 2
  br i1 %ok4a, label %t4b, label %fail4

t4b:
  %op_r    = call i8  @if_term_op(i32 %h_add)
  %bits_r  = call i8  @if_term_bits(i32 %h_add)
  %flags_r = call i16 @if_term_flags(i32 %h_add)
  %lhs_r   = call i32 @if_term_lhs(i32 %h_add)
  %rhs_r   = call i32 @if_term_rhs(i32 %h_add)

  %e_op    = icmp eq i8  %op_r, 10
  %e_bits  = icmp eq i8  %bits_r, 64
  %e_flags = icmp eq i16 %flags_r, 7
  %e_lhs   = icmp eq i32 %lhs_r, %h0
  %e_rhs   = icmp eq i32 %rhs_r, %h1

  %a1 = and i1 %e_op, %e_bits
  %a2 = and i1 %a1, %e_flags
  %a3 = and i1 %a2, %e_lhs
  %a4 = and i1 %a3, %e_rhs
  br i1 %a4, label %t5, label %fail4

; Test 5: O(1) structural equality & fail-closed out-of-bounds checks
t5:
  %eq_same = call i1 @if_term_eq(i32 %h_add, i32 2)
  %eq_diff = call i1 @if_term_eq(i32 %h0, i32 %h1)
  %eq_oob  = call i1 @if_term_eq(i32 999, i32 999)
  %oob_op  = call i8 @if_term_op(i32 999)
  %neg_op  = call i8 @if_term_op(i32 -1)

  %not_diff = xor i1 %eq_diff, true
  %not_oob  = xor i1 %eq_oob, true
  %oob_z1   = icmp eq i8 %oob_op, 0
  %oob_z2   = icmp eq i8 %neg_op, 0

  %b1 = and i1 %eq_same, %not_diff
  %b2 = and i1 %b1, %not_oob
  %b3 = and i1 %b2, %oob_z1
  %b4 = and i1 %b3, %oob_z2
  br i1 %b4, label %t6_reset, label %fail5

; Test 6: Full-capacity stress test: 65,536 unique inserts + 65,536 duplicate lookups + overflow (-1)
t6_reset:
  call void @if_arena_reset()
  br label %insert_loop

insert_loop:
  %i = phi i32 [ 0, %t6_reset ], [ %i_next, %insert_cont ]
  %done_ins = icmp uge i32 %i, 65536
  br i1 %done_ins, label %verify_full_count, label %insert_body

insert_body:
  %hid = call i32 @if_term_intern(i8 2, i8 32, i16 1, i32 %i, i32 12345)
  %ok_hid = icmp eq i32 %hid, %i
  br i1 %ok_hid, label %insert_cont, label %fail6

insert_cont:
  %i_next = add i32 %i, 1
  br label %insert_loop

verify_full_count:
  %c_full = call i32 @if_arena_count()
  %ok_full = icmp eq i32 %c_full, 65536
  br i1 %ok_full, label %lookup_loop, label %fail7

lookup_loop:
  %j = phi i32 [ 0, %verify_full_count ], [ %j_next, %lookup_cont ]
  %done_lkp = icmp uge i32 %j, 65536
  br i1 %done_lkp, label %test_overflow, label %lookup_body

lookup_body:
  %dup_id = call i32 @if_term_intern(i8 2, i8 32, i16 1, i32 %j, i32 12345)
  %ok_dup = icmp eq i32 %dup_id, %j
  br i1 %ok_dup, label %lookup_cont, label %fail8

lookup_cont:
  %j_next = add i32 %j, 1
  br label %lookup_loop

test_overflow:
  %ov = call i32 @if_term_intern(i8 9, i8 64, i16 0, i32 777777, i32 888888)
  %ok_ov = icmp eq i32 %ov, -1
  br i1 %ok_ov, label %pass, label %fail9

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
