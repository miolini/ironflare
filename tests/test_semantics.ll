; IronFlare Ring-0 MLIR Semantics Test Suite (Profile v1 & Profile v2)
; Links directly against MLIR-lowered trusted/semantics/mir_v1.mlir & mir_v2.mlir.
; Exit code: 0 = all 16 semantic checks passed; 1..16 = failing check.

declare { i64, i32 } @if_mir_v1_eval_binop(i32, i64, i64, i32, i32, i32)
declare { i64, i32 } @if_mir_v2_slice_index(i64, i64, i64)
declare i32          @if_mir_v2_ptr_check(i64, i64, i64, i32, i64, i64, i32, i32)
declare i32          @if_mir_v2_tb_transition(i32, i32, i32)

define i32 @main() {
entry:
  ; 1. u8 checked add: 200 + 55 == 255, FAULT_NONE (0)
  %r1 = call { i64, i32 } @if_mir_v1_eval_binop(i32 1, i64 200, i64 55, i32 8, i32 0, i32 1)
  %v1 = extractvalue { i64, i32 } %r1, 0
  %f1 = extractvalue { i64, i32 } %r1, 1
  %ok1a = icmp eq i64 %v1, 255
  %ok1b = icmp eq i32 %f1, 0
  %ok1  = and i1 %ok1a, %ok1b
  br i1 %ok1, label %t2, label %fail1

t2:
  ; 2. u8 checked add overflow: 200 + 56 -> FAULT_PANIC (1)
  %r2 = call { i64, i32 } @if_mir_v1_eval_binop(i32 1, i64 200, i64 56, i32 8, i32 0, i32 1)
  %f2 = extractvalue { i64, i32 } %r2, 1
  %ok2 = icmp eq i32 %f2, 1
  br i1 %ok2, label %t3, label %fail2

t3:
  ; 3. u8 unchecked_add overflow: 200 + 56 -> FAULT_UB_OVERFLOW (2)
  %r3 = call { i64, i32 } @if_mir_v1_eval_binop(i32 6, i64 200, i64 56, i32 8, i32 0, i32 0)
  %f3 = extractvalue { i64, i32 } %r3, 1
  %ok3 = icmp eq i32 %f3, 2
  br i1 %ok3, label %t4, label %fail3

t4:
  ; 4. u8 wrapping_add: 200 + 56 == 0, FAULT_NONE (0)
  %r4 = call { i64, i32 } @if_mir_v1_eval_binop(i32 15, i64 200, i64 56, i32 8, i32 0, i32 1)
  %v4 = extractvalue { i64, i32 } %r4, 0
  %f4 = extractvalue { i64, i32 } %r4, 1
  %ok4a = icmp eq i64 %v4, 0
  %ok4b = icmp eq i32 %f4, 0
  %ok4  = and i1 %ok4a, %ok4b
  br i1 %ok4, label %t5, label %fail4

t5:
  ; 5. i8 signed div overflow: -128 / -1 -> FAULT_UB_DIV_OVERFLOW (4)
  %r5 = call { i64, i32 } @if_mir_v1_eval_binop(i32 4, i64 128, i64 255, i32 8, i32 1, i32 1)
  %f5 = extractvalue { i64, i32 } %r5, 1
  %ok5 = icmp eq i32 %f5, 4
  br i1 %ok5, label %t6, label %fail5

t6:
  ; 6. unchecked_div_exact(12, 3) == 4, FAULT_NONE (0)
  %r6 = call { i64, i32 } @if_mir_v1_eval_binop(i32 9, i64 12, i64 3, i32 64, i32 0, i32 0)
  %v6 = extractvalue { i64, i32 } %r6, 0
  %f6 = extractvalue { i64, i32 } %r6, 1
  %ok6a = icmp eq i64 %v6, 4
  %ok6b = icmp eq i32 %f6, 0
  %ok6  = and i1 %ok6a, %ok6b
  br i1 %ok6, label %t7, label %fail6

t7:
  ; 7. unchecked_div_exact(12, 5) -> FAULT_UB_DIV_INEXACT (5)
  %r7 = call { i64, i32 } @if_mir_v1_eval_binop(i32 9, i64 12, i64 5, i32 64, i32 0, i32 0)
  %f7 = extractvalue { i64, i32 } %r7, 1
  %ok7 = icmp eq i32 %f7, 5
  br i1 %ok7, label %t8, label %fail7

t8:
  ; 8. unchecked_div_exact(1, 0) -> FAULT_UB_DIV_ZERO (3)
  %r8 = call { i64, i32 } @if_mir_v1_eval_binop(i32 9, i64 1, i64 0, i32 64, i32 0, i32 0)
  %f8 = extractvalue { i64, i32 } %r8, 1
  %ok8 = icmp eq i32 %f8, 3
  br i1 %ok8, label %t9, label %fail8

t9:
  ; 9. unchecked_shl(1, 32) on u32 -> FAULT_UB_SHIFT (6)
  %r9 = call { i64, i32 } @if_mir_v1_eval_binop(i32 10, i64 1, i64 32, i32 32, i32 0, i32 0)
  %f9 = extractvalue { i64, i32 } %r9, 1
  %ok9 = icmp eq i32 %f9, 6
  br i1 %ok9, label %t10, label %fail9

t10:
  ; 10. Fail-closed unknown opcode 99 -> FAULT_UNSUPPORTED (255)
  %r10 = call { i64, i32 } @if_mir_v1_eval_binop(i32 99, i64 1, i64 2, i32 64, i32 0, i32 0)
  %f10 = extractvalue { i64, i32 } %r10, 1
  %ok10 = icmp eq i32 %f10, 255
  br i1 %ok10, label %t11, label %fail10

t11:
  ; 11. Profile v2 slice index valid: idx=3, len=10, elem_size=8 -> (24, FAULT_NONE)
  %r11 = call { i64, i32 } @if_mir_v2_slice_index(i64 3, i64 10, i64 8)
  %v11 = extractvalue { i64, i32 } %r11, 0
  %f11 = extractvalue { i64, i32 } %r11, 1
  %ok11a = icmp eq i64 %v11, 24
  %ok11b = icmp eq i32 %f11, 0
  %ok11  = and i1 %ok11a, %ok11b
  br i1 %ok11, label %t12, label %fail11

t12:
  ; 12. Profile v2 slice index OOB: idx=10, len=10 -> FAULT_UB_OOB (7)
  %r12 = call { i64, i32 } @if_mir_v2_slice_index(i64 10, i64 10, i64 8)
  %f12 = extractvalue { i64, i32 } %r12, 1
  %ok12 = icmp eq i32 %f12, 7
  br i1 %ok12, label %t13, label %fail12

t13:
  ; 13. Profile v2 ptr check valid: addr=0x1008, base=0x1000, len=64, live=1, size=8, align=8, Active(1), write=1 -> 0
  %f13 = call i32 @if_mir_v2_ptr_check(i64 4104, i64 4096, i64 64, i32 1, i64 8, i64 8, i32 1, i32 1)
  %ok13 = icmp eq i32 %f13, 0
  br i1 %ok13, label %t14, label %fail13

t14:
  ; 14. Profile v2 ptr check misaligned: addr=0x1004, align=8 -> FAULT_UB_ALIGNMENT (9)
  %f14 = call i32 @if_mir_v2_ptr_check(i64 4100, i64 4096, i64 64, i32 1, i64 8, i64 8, i32 1, i32 0)
  %ok14 = icmp eq i32 %f14, 9
  br i1 %ok14, label %t15, label %fail14

t15:
  ; 15. Profile v2 Tree Borrows: Frozen(2) write -> FAULT_UB_PROVENANCE (10)
  %f15 = call i32 @if_mir_v2_ptr_check(i64 4104, i64 4096, i64 64, i32 1, i64 8, i64 8, i32 2, i32 1)
  %ok15 = icmp eq i32 %f15, 10
  br i1 %ok15, label %t16, label %fail15

t16:
  ; 16. Tree Borrows transitions: Reserved(0)+child write->Active(1); Active(1)+foreign read->Frozen(2); Frozen(2)+foreign write->Disabled(3)
  %tb1 = call i32 @if_mir_v2_tb_transition(i32 0, i32 1, i32 1)
  %tb2 = call i32 @if_mir_v2_tb_transition(i32 %tb1, i32 0, i32 0)
  %tb3 = call i32 @if_mir_v2_tb_transition(i32 %tb2, i32 0, i32 1)
  %ok16a = icmp eq i32 %tb1, 1
  %ok16b = icmp eq i32 %tb2, 2
  %ok16c = icmp eq i32 %tb3, 3
  %ok16_1 = and i1 %ok16a, %ok16b
  %ok16   = and i1 %ok16_1, %ok16c
  br i1 %ok16, label %pass, label %fail16

pass:
  ret i32 0
fail1:  ret i32 1
fail2:  ret i32 2
fail3:  ret i32 3
fail4:  ret i32 4
fail5:  ret i32 5
fail6:  ret i32 6
fail7:  ret i32 7
fail8:  ret i32 8
fail9:  ret i32 9
fail10: ret i32 10
fail11: ret i32 11
fail12: ret i32 12
fail13: ret i32 13
fail14: ret i32 14
fail15: ret i32 15
fail16: ret i32 16
}
