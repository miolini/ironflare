// IronFlare Ring-0 Semantics: Canonical Rust MIR Profile v2
// (Borrowed Slices, Arrays, Raw-Pointer Provenance, Alignment & Tree Borrows)
//
// Fault codes:
//   0  = FAULT_NONE
//   2  = FAULT_UB_OVERFLOW
//   7  = FAULT_UB_OOB
//   8  = FAULT_UB_NULL_PTR
//   9  = FAULT_UB_ALIGNMENT
//   10 = FAULT_UB_PROVENANCE
//
// Tree Borrows states:
//   0 = Reserved
//   1 = Active
//   2 = Frozen
//   3 = Disabled

module {
  // Slice / array indexing bounds & byte-offset computation.
  // Returns (byte_offset, fault_code).
  func.func @if_mir_v2_slice_index(%idx: i64, %len: i64, %elem_size: i64) -> (i64, i32) {
    %z64 = arith.constant 0 : i64
    %c0  = arith.constant 0 : i32
    %c2  = arith.constant 2 : i32
    %c7  = arith.constant 7 : i32

    %oob = arith.cmpi uge, %idx, %len : i64
    cf.cond_br %oob, ^bb_oob, ^bb_mul

  ^bb_mul:
    %lo, %hi = arith.mului_extended %idx, %elem_size : i64
    %ov = arith.cmpi ne, %hi, %z64 : i64
    %rv = arith.select %ov, %z64, %lo : i64
    %rf = arith.select %ov, %c2, %c0 : i32
    return %rv, %rf : i64, i32

  ^bb_oob:
    return %z64, %c7 : i64, i32
  }

  // Raw pointer dereference & provenance validation (Miri / Tree Borrows compatible).
  // Returns fault_code (0 = safe).
  func.func @if_mir_v2_ptr_check(
      %addr: i64,
      %alloc_base: i64,
      %alloc_len: i64,
      %alloc_live: i32,
      %access_size: i64,
      %align: i64,
      %tb_state: i32,
      %is_write: i32) -> i32 {
    %z64  = arith.constant 0 : i64
    %one64 = arith.constant 1 : i64
    %c0   = arith.constant 0 : i32
    %c2   = arith.constant 2 : i32
    %c3   = arith.constant 3 : i32
    %c7   = arith.constant 7 : i32
    %c8   = arith.constant 8 : i32
    %c9   = arith.constant 9 : i32
    %c10  = arith.constant 10 : i32

    // 1. Non-null check
    %is_null = arith.cmpi eq, %addr, %z64 : i64
    cf.cond_br %is_null, ^bb_ret(%c8 : i32), ^bb_align

  ^bb_align:
    // 2. Power-of-two alignment check
    %al_zero = arith.cmpi eq, %align, %z64 : i64
    %al_m1   = arith.subi %align, %one64 : i64
    %al_pow  = arith.andi %align, %al_m1 : i64
    %not_pow = arith.cmpi ne, %al_pow, %z64 : i64
    %misal_m = arith.andi %addr, %al_m1 : i64
    %misal   = arith.cmpi ne, %misal_m, %z64 : i64
    %bad_al1 = arith.ori %al_zero, %not_pow : i1
    %bad_al  = arith.ori %bad_al1, %misal : i1
    cf.cond_br %bad_al, ^bb_ret(%c9 : i32), ^bb_live

  ^bb_live:
    // 3. Live allocation provenance check (use-after-free detection)
    %dead = arith.cmpi eq, %alloc_live, %c0 : i32
    cf.cond_br %dead, ^bb_ret(%c10 : i32), ^bb_bounds

  ^bb_bounds:
    // 4. In-bounds provenance check: alloc_base <= addr && (addr - alloc_base) + access_size <= alloc_len
    %below = arith.cmpi ult, %addr, %alloc_base : i64
    cf.cond_br %below, ^bb_ret(%c7 : i32), ^bb_bounds_hi

  ^bb_bounds_hi:
    %off = arith.subi %addr, %alloc_base : i64
    %end, %carry = arith.addui_extended %off, %access_size : i64, i1
    %above = arith.cmpi ugt, %end, %alloc_len : i64
    %oob = arith.ori %carry, %above : i1
    cf.cond_br %oob, ^bb_ret(%c7 : i32), ^bb_tb

  ^bb_tb:
    // 5. Tree Borrows permission check
    %is_dis = arith.cmpi eq, %tb_state, %c3 : i32
    %is_frz = arith.cmpi eq, %tb_state, %c2 : i32
    %wr_b   = arith.cmpi ne, %is_write, %c0 : i32
    %frz_wr = arith.andi %is_frz, %wr_b : i1
    %tb_ub  = arith.ori %is_dis, %frz_wr : i1
    %final  = arith.select %tb_ub, %c10, %c0 : i32
    return %final : i32

  ^bb_ret(%code: i32):
    return %code : i32
  }

  // Tree Borrows permission state transition automaton.
  // States: 0=Reserved, 1=Active, 2=Frozen, 3=Disabled.
  func.func @if_mir_v2_tb_transition(%cur: i32, %is_child: i32, %is_write: i32) -> i32 {
    %c0 = arith.constant 0 : i32
    %c1 = arith.constant 1 : i32
    %c2 = arith.constant 2 : i32
    %c3 = arith.constant 3 : i32

    %child_b = arith.cmpi ne, %is_child, %c0 : i32
    %write_b = arith.cmpi ne, %is_write, %c0 : i32

    %is_res = arith.cmpi eq, %cur, %c0 : i32
    %is_act = arith.cmpi eq, %cur, %c1 : i32
    %is_frz = arith.cmpi eq, %cur, %c2 : i32

    // Child access:
    //   Reserved + write -> Active
    //   Frozen   + write -> Disabled (UB)
    //   otherwise stay in %cur
    %c_res_wr = arith.andi %is_res, %write_b : i1
    %c_frz_wr = arith.andi %is_frz, %write_b : i1
    %c_s0 = arith.select %c_res_wr, %c1, %cur : i32
    %child_next = arith.select %c_frz_wr, %c3, %c_s0 : i32

    // Foreign access:
    //   Any write -> Disabled
    //   Active + read -> Frozen
    //   otherwise stay in %cur
    %f_s0 = arith.select %is_act, %c2, %cur : i32
    %foreign_next = arith.select %write_b, %c3, %f_s0 : i32

    %cand = arith.select %child_b, %child_next, %foreign_next : i32
    // Fail-closed: any out-of-range state (> 3) transitions to Disabled (3)
    %bad_state = arith.cmpi ugt, %cur, %c3 : i32
    %next = arith.select %bad_state, %c3, %cand : i32
    return %next : i32
  }
}
