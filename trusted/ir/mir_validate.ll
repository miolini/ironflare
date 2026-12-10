; IronFlare Ring-1 TCB: O(N) Single-Pass Fail-Closed MIR Bytecode Validator
;
; Validates the flat IFMR v1 binary layout before the untrusted engine runs.
; Pure LLVM IR (.ll), zero heap allocation, zero external libs, nounwind.
;
; Return codes:
;   0 = VALID
;   1 = ERR_BAD_MAGIC
;   2 = ERR_BAD_SCHEMA_VERSION
;   3 = ERR_BAD_PROFILE_VERSION
;   4 = ERR_BOUNDS_LIMITS
;   5 = ERR_UNSUPPORTED_OP
;   6 = ERR_LOCAL_OOB
;   7 = ERR_BAD_BITWIDTH

%struct.MirHeader  = type { i32, i32, i32, i32, i32, i32, i32, i32 }
%struct.MirSpec    = type { i64, i64, i64 }
%struct.MirPrecond = type { i32, i32, i32, i32, i64, i64 }
%struct.MirInst    = type { i32, i32, i32, i32, i32, i32, i64 }

define i32 @if_mir_validate(ptr nocapture readonly %buf, i64 %buf_len) #0 {
entry:
  ; Minimum size: sizeof(MirHeader)=32 + sizeof(MirSpec)=24 = 56 bytes
  %too_short = icmp ult i64 %buf_len, 56
  br i1 %too_short, label %err_bounds, label %check_magic

check_magic:
  %p_magic = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 0
  %magic   = load i32, ptr %p_magic, align 4
  %ok_mag  = icmp eq i32 %magic, 1380795977 ; "IFMR" = 0x524D4649
  br i1 %ok_mag, label %check_schema, label %err_magic

check_schema:
  %p_sch  = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 1
  %schema = load i32, ptr %p_sch, align 4
  %ok_sch = icmp eq i32 %schema, 1
  br i1 %ok_sch, label %check_profile, label %err_schema

check_profile:
  %p_prof = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 2
  %prof   = load i32, ptr %p_prof, align 4
  %is_p1  = icmp eq i32 %prof, 1
  %is_p2  = icmp eq i32 %prof, 2
  %ok_pr  = or i1 %is_p1, %is_p2
  br i1 %ok_pr, label %check_counts, label %err_profile

check_counts:
  %p_nloc  = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 3
  %p_ninst = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 4
  %p_ovchk = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 5
  %p_skind = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 6
  %p_npre  = getelementptr inbounds %struct.MirHeader, ptr %buf, i64 0, i32 7
  %nloc    = load i32, ptr %p_nloc, align 4
  %ninst   = load i32, ptr %p_ninst, align 4
  %ovchk   = load i32, ptr %p_ovchk, align 4
  %skind   = load i32, ptr %p_skind, align 4
  %npre    = load i32, ptr %p_npre, align 4

  %loc_lo  = icmp sge i32 %nloc, 1
  %loc_hi  = icmp sle i32 %nloc, 4096
  %ins_lo  = icmp sge i32 %ninst, 0
  %ins_hi  = icmp sle i32 %ninst, 65536
  %ov_ok   = icmp ule i32 %ovchk, 1
  %sk_ok   = icmp ule i32 %skind, 3
  %pre_lo  = icmp sge i32 %npre, 0
  %pre_hi  = icmp sle i32 %npre, 64

  %c1 = and i1 %loc_lo, %loc_hi
  %c2 = and i1 %ins_lo, %ins_hi
  %c3 = and i1 %pre_lo, %pre_hi
  %c4 = and i1 %ov_ok, %sk_ok
  %c12 = and i1 %c1, %c2
  %c34 = and i1 %c3, %c4
  %c_ok = and i1 %c12, %c34
  br i1 %c_ok, label %check_total_size, label %err_bounds

check_total_size:
  %npre64  = zext i32 %npre to i64
  %ninst64 = zext i32 %ninst to i64
  %pre_sz  = mul nuw i64 %npre64, 32
  %ins_sz  = mul nuw i64 %ninst64, 32
  %sz0     = add nuw i64 56, %pre_sz
  %req_sz  = add nuw i64 %sz0, %ins_sz
  %fit     = icmp uge i64 %buf_len, %req_sz
  br i1 %fit, label %pre_loop_init, label %err_bounds

pre_loop_init:
  %pre_base = getelementptr inbounds i8, ptr %buf, i64 56
  %has_pre  = icmp ne i32 %npre, 0
  br i1 %has_pre, label %pre_loop, label %inst_loop_init

pre_loop:
  %pi = phi i32 [ 0, %pre_loop_init ], [ %pi_next, %pre_ok ]
  %pidx = zext i32 %pi to i64
  %pp_kind = getelementptr inbounds %struct.MirPrecond, ptr %pre_base, i64 %pidx, i32 0
  %pp_la   = getelementptr inbounds %struct.MirPrecond, ptr %pre_base, i64 %pidx, i32 1
  %pp_lb   = getelementptr inbounds %struct.MirPrecond, ptr %pre_base, i64 %pidx, i32 2
  %pkind   = load i32, ptr %pp_kind, align 4
  %pla     = load i32, ptr %pp_la, align 4
  %plb     = load i32, ptr %pp_lb, align 4

  %pk_lo   = icmp sge i32 %pkind, 1
  %pk_hi   = icmp sle i32 %pkind, 5
  %pk_ok   = and i1 %pk_lo, %pk_hi
  br i1 %pk_ok, label %pre_chk_loc, label %err_unsup

pre_chk_loc:
  %la_ok = icmp ult i32 %pla, %nloc
  %lb_ok = icmp ult i32 %plb, %nloc
  %ll_ok = and i1 %la_ok, %lb_ok
  br i1 %ll_ok, label %pre_ok, label %err_local

pre_ok:
  %pi_next = add nuw nsw i32 %pi, 1
  %p_done  = icmp eq i32 %pi_next, %npre
  br i1 %p_done, label %inst_loop_init, label %pre_loop

inst_loop_init:
  %inst_off  = add nuw i64 56, %pre_sz
  %inst_base = getelementptr inbounds i8, ptr %buf, i64 %inst_off
  %has_inst  = icmp ne i32 %ninst, 0
  br i1 %has_inst, label %inst_loop, label %valid_done

inst_loop:
  %ii   = phi i32 [ 0, %inst_loop_init ], [ %ii_next, %inst_ok ]
  %iidx = zext i32 %ii to i64

  %ip_op   = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 0
  %ip_dst  = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 1
  %ip_lhs  = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 2
  %ip_rhs  = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 3
  %ip_bits = getelementptr inbounds %struct.MirInst, ptr %inst_base, i64 %iidx, i32 4

  %iop   = load i32, ptr %ip_op, align 4
  %idst  = load i32, ptr %ip_dst, align 4
  %ilhs  = load i32, ptr %ip_lhs, align 4
  %irhs  = load i32, ptr %ip_rhs, align 4
  %ibits = load i32, ptr %ip_bits, align 4

  ; Opcode allowlist: 1..26 (includes BitAnd/BitOr/BitXor=22..24, LoopHeader/Backedge=25..26)
  %op_lo = icmp sge i32 %iop, 1
  %op_hi = icmp sle i32 %iop, 26
  %op_ok = and i1 %op_lo, %op_hi
  br i1 %op_ok, label %chk_profile_gate, label %err_unsup

chk_profile_gate:
  ; Profile v2 ops (17=SLICE_INDEX, 18=PTR_DEREF) require profile_version >= 2
  %is_v2_a = icmp eq i32 %iop, 17
  %is_v2_b = icmp eq i32 %iop, 18
  %is_v2   = or i1 %is_v2_a, %is_v2_b
  %not_v2  = icmp slt i32 %prof, 2
  %gate_fail = and i1 %is_v2, %not_v2
  br i1 %gate_fail, label %err_unsup, label %chk_locals

chk_locals:
  %d_ok = icmp ult i32 %idst, %nloc
  %l_ok = icmp ult i32 %ilhs, %nloc
  %r_ok = icmp ult i32 %irhs, %nloc
  %dl_ok = and i1 %d_ok, %l_ok
  %dlr_ok = and i1 %dl_ok, %r_ok
  br i1 %dlr_ok, label %chk_bits, label %err_local

chk_bits:
  %b8  = icmp eq i32 %ibits, 8
  %b16 = icmp eq i32 %ibits, 16
  %b32 = icmp eq i32 %ibits, 32
  %b64 = icmp eq i32 %ibits, 64
  %b1  = or i1 %b8, %b16
  %b2  = or i1 %b32, %b64
  %bok = or i1 %b1, %b2
  br i1 %bok, label %inst_ok, label %err_bits

inst_ok:
  %ii_next = add nuw nsw i32 %ii, 1
  %i_done  = icmp eq i32 %ii_next, %ninst
  br i1 %i_done, label %valid_done, label %inst_loop

valid_done:
  ret i32 0

err_magic:   ret i32 1
err_schema:  ret i32 2
err_profile: ret i32 3
err_bounds:  ret i32 4
err_unsup:   ret i32 5
err_local:   ret i32 6
err_bits:    ret i32 7
}

attributes #0 = { nounwind readonly }
