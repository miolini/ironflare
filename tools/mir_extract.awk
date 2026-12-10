# IronFlare Mechanical rustc MIR Parser & IFMR Text Emitter (Pure AWK, Zero Python)
#
# Variables:
#   mode            : "emit" (default) or "list"
#   target_fn       : function name to emit (in "emit" mode)
#   spec_file       : optional path to combined spec + rust source text
#   overflow_checks : 1 or 0
#   profile_override: 0 (auto), 1, or 2

function trim(s) {
  sub(/^[ \t\r\n]+/, "", s)
  sub(/[ \t\r\n]+$/, "", s)
  return s
}

function type_bits(ty,   t) {
  t = trim(ty)
  if (substr(t, 1, 1) == "(" && index(t, ",") > 0) {
    t = substr(t, 2, index(t, ",") - 2)
    t = trim(t)
  }
  if (t == "u8" || t == "i8" || t == "bool") return 8
  if (t == "u16" || t == "i16") return 16
  if (t == "u32" || t == "i32") return 32
  return 64
}

function type_profile(ty,   t) {
  t = trim(ty)
  if (index(t, "&[") > 0 || index(t, "&mut [") > 0 || index(t, "*const") > 0 || index(t, "*mut") > 0 || index(t, "[u") > 0 || index(t, "[i") > 0) {
    return 2
  }
  return 1
}

function type_signed(ty,   t) {
  t = trim(ty)
  if (substr(t, 1, 1) == "(" && index(t, ",") > 0) {
    t = substr(t, 2, index(t, ",") - 2)
    t = trim(t)
  }
  if (t == "i8" || t == "i16" || t == "i32" || t == "i64" || t == "isize") return 1
  return 0
}

function parse_local(expr,   m) {
  if (match(expr, /_[0-9]+/)) {
    return substr(expr, RSTART + 1, RLENGTH - 1) + 0
  }
  return -1
}

function parse_const(expr,   s) {
  if (match(expr, /const[ \t]+-?[0-9]+/)) {
    s = substr(expr, RSTART, RLENGTH)
    sub(/^const[ \t]+/, "", s)
    return s
  }
  if (expr ~ /const[ \t]+true/) return "1"
  if (expr ~ /const[ \t]+false/) return "0"
  return ""
}

function add_inst(fn, op, dst, lhs, rhs, bits, flags, imm,   n) {
  n = ++fn_ninst[fn]
  ins_op[fn, n] = op
  ins_dst[fn, n] = dst
  ins_lhs[fn, n] = lhs
  ins_rhs[fn, n] = rhs
  ins_bits[fn, n] = bits
  ins_flags[fn, n] = flags
  ins_imm[fn, n] = imm
  if (dst > fn_maxloc[fn]) fn_maxloc[fn] = dst
  if (lhs > fn_maxloc[fn]) fn_maxloc[fn] = lhs
  if (rhs > fn_maxloc[fn]) fn_maxloc[fn] = rhs
}

function resolve_operand(fn, expr, bits,   lid, cv, tid) {
  lid = parse_local(expr)
  if (lid >= 0) return lid
  cv = parse_const(expr)
  if (cv != "") {
    tid = ++fn_maxloc[fn]
    loc_bits[fn, tid] = bits
    add_inst(fn, 1, tid, 0, 0, bits, 0, cv)
    return tid
  }
  return 0
}

function finalize_fn(fn) {
  if (fn == "") return
  add_inst(fn, 21, 0, 0, 0, loc_bits[fn, 0], 0, 0)
  fn_nloc[fn] = fn_maxloc[fn] + 1
}

# Match top-level `fn <name>(<params>) [-> <ret>] {`
/^fn[ \t]+/ && /\{[ \t]*$/ {
  finalize_fn(cur_fn)
  line = $0
  sub(/^fn[ \t]+/, "", line)
  p_open = index(line, "(")
  raw_name = trim(substr(line, 1, p_open - 1))
  rest = substr(line, p_open + 1)
  p_close = index(rest, ")")
  params_str = trim(substr(rest, 1, p_close - 1))
  after = substr(rest, p_close + 1)
  ret_ty = "()"
  if (match(after, /->[ \t]*[^{]+/)) {
    ret_ty = trim(substr(after, RSTART + 2, RLENGTH - 2))
  }

  cur_fn = raw_name
  fn_order[++fn_count] = cur_fn
  fn_exists[cur_fn] = 1
  fn_prof[cur_fn] = type_profile(ret_ty)
  fn_maxloc[cur_fn] = 0
  fn_ninst[cur_fn] = 0
  fn_ncalls[cur_fn] = 0
  fn_unsup[cur_fn] = ""
  loc_bits[cur_fn, 0] = type_bits(ret_ty)
  loc_sig[cur_fn, 0] = type_signed(ret_ty)

  delete cmp_op; delete cmp_l; delete cmp_rl; delete cmp_rc
  delete sl_alias; delete bb_g_cnt; delete bb_g_op; delete bb_g_l; delete bb_g_r

  if (params_str != "") {
    np = split(params_str, parr, ",")
    for (pi = 1; pi <= np; pi++) {
      ps = trim(parr[pi])
      cpos = index(ps, ":")
      if (cpos > 0) {
        plid = parse_local(substr(ps, 1, cpos - 1))
        pty = trim(substr(ps, cpos + 1))
        if (plid >= 0) {
          loc_bits[cur_fn, plid] = type_bits(pty)
          loc_sig[cur_fn, plid] = type_signed(pty)
          if (type_profile(pty) > fn_prof[cur_fn]) fn_prof[cur_fn] = type_profile(pty)
          if (plid > fn_maxloc[cur_fn]) fn_maxloc[cur_fn] = plid
        }
      }
    }
  }
  next
}

cur_fn != "" {
  s = trim($0)
  if (s == "" || substr(s, 1, 2) == "//" || substr(s, 1, 7) == "Storage") next

  if (index(s, "asm!") > 0 || index(s, "inline_asm") > 0) {
    fn_unsup[cur_fn] = "inline assembly is outside the Rust Abstract Machine"
    next
  }

  # debug var => _N;
  if (match(s, /^debug[ \t]+[a-zA-Z_][a-zA-Z0-9_]*[ \t]*=>[ \t]*_[0-9]+;/)) {
    tmp = s
    sub(/^debug[ \t]+/, "", tmp)
    eqp = index(tmp, "=>")
    vname = trim(substr(tmp, 1, eqp - 1))
    vlid = parse_local(substr(tmp, eqp + 2))
    if (vlid >= 0) fn_param[cur_fn, vname] = vlid
    next
  }

  # let [mut] _N: <type>;
  if (match(s, /^let[ \t]+(mut[ \t]+)?_[0-9]+[ \t]*:/)) {
    cpos = index(s, ":")
    lid = parse_local(substr(s, 1, cpos - 1))
    lty = substr(s, cpos + 1)
    sub(/;[ \t]*$/, "", lty)
    lty = trim(lty)
    if (lid >= 0) {
      loc_bits[cur_fn, lid] = type_bits(lty)
      loc_sig[cur_fn, lid] = type_signed(lty)
      if (type_profile(lty) > fn_prof[cur_fn]) fn_prof[cur_fn] = type_profile(lty)
      if (lid > fn_maxloc[cur_fn]) fn_maxloc[cur_fn] = lid
    }
    next
  }

  # Basic block header: bb0: {
  if (match(s, /^bb[0-9]+([ \t]*\([^)]*\))?[ \t]*:[ \t]*\{/)) {
    match(s, /^bb[0-9]+/)
    cur_bb = substr(s, RSTART, RLENGTH)
    cur_bb_num = substr(cur_bb, 3) + 0
    bb_start_inst[cur_fn, cur_bb_num] = fn_ninst[cur_fn] + 1
    gc = bb_g_cnt[cur_bb] + 0
    for (gi = 1; gi <= gc; gi++) {
      add_inst(cur_fn, bb_g_op[cur_bb, gi], 0, bb_g_l[cur_bb, gi], bb_g_r[cur_bb, gi], 64, 0, 0)
    }
    next
  }

  # CFG back-edge detection: `goto -> bbK;` where K <= cur_bb_num
  if (match(s, /^goto[ \t]*->[ \t]*bb[0-9]+;/)) {
    match(s, /bb[0-9]+/)
    tgt_num = substr(s, RSTART + 2, RLENGTH - 2) + 0
    if (tgt_num <= cur_bb_num) {
      hdr_idx = ((cur_fn, tgt_num) in bb_start_inst) ? (bb_start_inst[cur_fn, tgt_num] - 1) : 0
      add_inst(cur_fn, 26, 0, 0, 0, 64, 0, hdr_idx)
    }
    next
  }

  # switchInt(move _3) -> [0: bb2, otherwise: bb1];
  if (match(s, /^switchInt\((move|copy)[ \t]+_[0-9]+\)[ \t]*->[ \t]*\[0:[ \t]*bb[0-9]+,[ \t]*otherwise:[ \t]*bb[0-9]+\]/)) {
    cond_id = parse_local(s)
    match(s, /0:[ \t]*bb[0-9]+/)
    fbb = substr(s, RSTART, RLENGTH); sub(/^0:[ \t]*/, "", fbb)
    match(s, /otherwise:[ \t]*bb[0-9]+/)
    tbb = substr(s, RSTART, RLENGTH); sub(/^otherwise:[ \t]*/, "", tbb)
    if (cond_id in cmp_op) {
      cop = cmp_op[cond_id]
      if (cop == "Eq" && cmp_rc[cond_id] == "0") {
        gi = ++bb_g_cnt[fbb]
        bb_g_op[fbb, gi] = 20; bb_g_l[fbb, gi] = cmp_l[cond_id]; bb_g_r[fbb, gi] = 0
      } else if (cop == "Ne" && cmp_rc[cond_id] == "0") {
        gi = ++bb_g_cnt[tbb]
        bb_g_op[tbb, gi] = 20; bb_g_l[tbb, gi] = cmp_l[cond_id]; bb_g_r[tbb, gi] = 0
      } else if (cop == "Lt" && cmp_rl[cond_id] >= 0) {
        trhs = (cmp_rl[cond_id] in sl_alias) ? sl_alias[cmp_rl[cond_id]] : cmp_rl[cond_id]
        gi = ++bb_g_cnt[tbb]
        bb_g_op[tbb, gi] = 19; bb_g_l[tbb, gi] = cmp_l[cond_id]; bb_g_r[tbb, gi] = trhs
      }
    }
    next
  }

  # Call terminator: `_dst = callee(args) -> [`
  if (match(s, /^_[0-9]+[ \t]*=[ \t]*[^=].*\([^)]*\)[ \t]*->[ \t]*\[/)) {
    eqp = index(s, "=")
    dst = parse_local(substr(s, 1, eqp - 1))
    rhs = trim(substr(s, eqp + 1))
    arrp = index(rhs, "->")
    call_part = trim(substr(rhs, 1, arrp - 1))
    # Find last '(' for argument list
    lp = 0
    for (ci = length(call_part); ci >= 1; ci--) {
      if (substr(call_part, ci, 1) == "(") { lp = ci; break }
    }
    callee = trim(substr(call_part, 1, lp - 1))
    args_s = substr(call_part, lp + 1)
    sub(/\)[ \t]*$/, "", args_s)
    bits = ( (cur_fn, dst) in loc_bits ) ? loc_bits[cur_fn, dst] : 64
    sflag = ( (cur_fn, dst) in loc_sig ) ? loc_sig[cur_fn, dst] : 0
    na = (trim(args_s) == "") ? 0 : split(args_s, aarr, ",")

    if (index(callee, "slice") > 0 && callee ~ /::len$/ && na >= 1) {
      slid = parse_local(aarr[1])
      if (slid >= 0) sl_alias[dst] = slid
      next
    }
    if (index(callee, "unchecked_div_exact") > 0 && na >= 2) {
      a0 = resolve_operand(cur_fn, aarr[1], bits); a1 = resolve_operand(cur_fn, aarr[2], bits)
      add_inst(cur_fn, 11, dst, a0, a1, bits, sflag, 0); next
    }
    if (index(callee, "unchecked_add") > 0 && na >= 2) {
      a0 = resolve_operand(cur_fn, aarr[1], bits); a1 = resolve_operand(cur_fn, aarr[2], bits)
      add_inst(cur_fn, 8, dst, a0, a1, bits, sflag, 0); next
    }
    if (index(callee, "unchecked_sub") > 0 && na >= 2) {
      a0 = resolve_operand(cur_fn, aarr[1], bits); a1 = resolve_operand(cur_fn, aarr[2], bits)
      add_inst(cur_fn, 9, dst, a0, a1, bits, sflag, 0); next
    }
    if (index(callee, "unchecked_mul") > 0 && na >= 2) {
      a0 = resolve_operand(cur_fn, aarr[1], bits); a1 = resolve_operand(cur_fn, aarr[2], bits)
      add_inst(cur_fn, 10, dst, a0, a1, bits, sflag, 0); next
    }
    if (index(callee, "unchecked_shl") > 0 && na >= 2) {
      a0 = resolve_operand(cur_fn, aarr[1], bits); a1 = resolve_operand(cur_fn, aarr[2], bits)
      add_inst(cur_fn, 12, dst, a0, a1, bits, sflag, 0); next
    }
    if (index(callee, "unchecked_shr") > 0 && na >= 2) {
      a0 = resolve_operand(cur_fn, aarr[1], bits); a1 = resolve_operand(cur_fn, aarr[2], bits)
      add_inst(cur_fn, 13, dst, a0, a1, bits, sflag, 0); next
    }
    if (index(callee, "wrapping_add") > 0 && na >= 2) {
      a0 = resolve_operand(cur_fn, aarr[1], bits); a1 = resolve_operand(cur_fn, aarr[2], bits)
      add_inst(cur_fn, 14, dst, a0, a1, bits, sflag, 0); next
    }
    if (index(callee, "wrapping_sub") > 0 && na >= 2) {
      a0 = resolve_operand(cur_fn, aarr[1], bits); a1 = resolve_operand(cur_fn, aarr[2], bits)
      add_inst(cur_fn, 15, dst, a0, a1, bits, sflag, 0); next
    }
    if (index(callee, "wrapping_mul") > 0 && na >= 2) {
      a0 = resolve_operand(cur_fn, aarr[1], bits); a1 = resolve_operand(cur_fn, aarr[2], bits)
      add_inst(cur_fn, 16, dst, a0, a1, bits, sflag, 0); next
    }
    if (index(callee, "slice") > 0 && index(callee, "get_unchecked") > 0 && na >= 2) {
      fn_prof[cur_fn] = 2
      a0 = resolve_operand(cur_fn, aarr[1], 64); a1 = resolve_operand(cur_fn, aarr[2], 64)
      add_inst(cur_fn, 17, dst, a1, a0, 64, 0, 8); next
    }

    # Local or external/FFI call
    if (index(callee, "::") == 0 || substr(callee, 1, 7) == "crate::") {
      cname = callee
      sub(/^.*::/, "", cname)
      cn = ++fn_ncalls[cur_fn]
      call_name[cur_fn, cn] = cname
      call_dst[cur_fn, cn] = dst
      call_nargs[cur_fn, cn] = na
      for (ai = 1; ai <= na; ai++) {
        call_arg[cur_fn, cn, ai] = resolve_operand(cur_fn, aarr[ai], 64)
      }
      call_pos[cur_fn, cn] = fn_ninst[cur_fn] + 1
      next
    }
    next
  }

  # Assignment: `_dst = <rhs>;`
  if (match(s, /^_[0-9]+[ \t]*=[ \t]*.*;[ \t]*$/)) {
    eqp = index(s, "=")
    dst = parse_local(substr(s, 1, eqp - 1))
    rhs = trim(substr(s, eqp + 1))
    sub(/;[ \t]*$/, "", rhs)
    rhs = trim(rhs)
    bits = ( (cur_fn, dst) in loc_bits ) ? loc_bits[cur_fn, dst] : 64
    if (dst > fn_maxloc[cur_fn]) fn_maxloc[cur_fn] = dst

    # Checked tuple extraction: move (_X.0: T) or move (_X.0)
    if (match(rhs, /^(move|copy)[ \t]*\(_[0-9]+\.0([ \t]*:[^)]+)?\)$/)) {
      src = parse_local(rhs)
      add_inst(cur_fn, 2, dst, src, 0, bits, 0, 0); next
    }

    # Raw pointer dereference: copy (*_X)
    if (match(rhs, /^(move|copy)[ \t]*\(\*_[0-9]+\)$/)) {
      fn_prof[cur_fn] = 2
      pl = parse_local(rhs)
      add_inst(cur_fn, 18, dst, pl, 0, 64, 0, int(bits / 8)); next
    }

    # Slice indexing: copy (*_slice)[_idx]
    if (match(rhs, /^(move|copy)[ \t]*\(\*_[0-9]+\)\[_[0-9]+\]$/)) {
      fn_prof[cur_fn] = 2
      bp = index(rhs, "[")
      sll = parse_local(substr(rhs, 1, bp - 1))
      ixl = parse_local(substr(rhs, bp + 1))
      add_inst(cur_fn, 17, dst, ixl, sll, 64, 0, int(bits / 8)); next
    }

    # PtrMetadata / Len of slice
    if (match(rhs, /^(PtrMetadata|Len)\(/)) {
      sll = parse_local(rhs)
      if (sll >= 0) sl_alias[dst] = sll
      next
    }

    # Binary op: Op(a, b)
    if (match(rhs, /^(AddWithOverflow|SubWithOverflow|MulWithOverflow|Add|Sub|Mul|Div|Rem|Shl|Shr|BitAnd|BitOr|BitXor|Lt|Ne|Eq)\(/)) {
      lp = index(rhs, "(")
      bop = substr(rhs, 1, lp - 1)
      inner = substr(rhs, lp + 1)
      sub(/\)[ \t]*$/, "", inner)
      cp = index(inner, ",")
      astr = trim(substr(inner, 1, cp - 1))
      bstr = trim(substr(inner, cp + 1))

      if (bop == "Eq" || bop == "Ne" || bop == "Lt") {
        lar = parse_local(astr); lbr = parse_local(bstr)
        car = parse_const(astr); cbr = parse_const(bstr)
        if (lar >= 0) {
          cmp_op[dst] = bop; cmp_l[dst] = lar; cmp_rl[dst] = lbr; cmp_rc[dst] = cbr
        } else if (lbr >= 0 && (bop == "Eq" || bop == "Ne") && car != "") {
          cmp_op[dst] = bop; cmp_l[dst] = lbr; cmp_rl[dst] = -1; cmp_rc[dst] = car
        }
        next
      }

      la = resolve_operand(cur_fn, astr, bits)
      lb = resolve_operand(cur_fn, bstr, bits)
      sflag = (( (cur_fn, dst) in loc_sig && loc_sig[cur_fn, dst] ) || ( (cur_fn, la) in loc_sig && loc_sig[cur_fn, la] )) ? 1 : 0
      op_code = 0
      if (bop == "Add" || bop == "AddWithOverflow") op_code = 3
      else if (bop == "Sub" || bop == "SubWithOverflow") op_code = 4
      else if (bop == "Mul" || bop == "MulWithOverflow") op_code = 5
      else if (bop == "Div") op_code = 6
      else if (bop == "Rem") op_code = 7
      else if (bop == "Shl") op_code = 12
      else if (bop == "Shr") op_code = 13
      else if (bop == "BitAnd") op_code = 22
      else if (bop == "BitOr") op_code = 23
      else if (bop == "BitXor") op_code = 24
      if (op_code > 0) add_inst(cur_fn, op_code, dst, la, lb, bits, sflag, 0)
      next
    }

    # Constant assignment
    if (substr(rhs, 1, 6) == "const ") {
      cv = parse_const(rhs)
      if (cv != "") {
        add_inst(cur_fn, 1, dst, 0, 0, bits, 0, cv); next
      }
    }

    # Simple copy/move
    if (match(rhs, /^(copy|move)[ \t]+_[0-9]+$/)) {
      src = parse_local(rhs)
      add_inst(cur_fn, 2, dst, src, 0, bits, 0, 0); next
    }
  }
}

function inline_fn(fn, stack, depth,   ci, pos, cname, cdst, na, ai, off, k, new_n, ni, j, tmp_op, tmp_dst, tmp_lhs, tmp_rhs, tmp_bits, tmp_flags, tmp_imm) {
  if (fn_ncalls[fn] == 0) return
  if (depth > 8) {
    fn_unsup[fn] = "call depth exceeded maximum bound"
    return
  }
  new_n = 0
  for (i = 1; i <= fn_ninst[fn]; i++) {
    for (ci = 1; ci <= fn_ncalls[fn]; ci++) {
      if (call_pos[fn, ci] == i) {
        cname = call_name[fn, ci]
        cdst = call_dst[fn, ci]
        na = call_nargs[fn, ci]
        if (index(stack, "|" cname "|") > 0 || cname == fn) {
          fn_unsup[fn] = "recursive call cycle `" cname "` is unsupported"
          return
        }
        if (!(cname in fn_exists)) {
          fn_unsup[fn] = "unresolved external/FFI call `" cname "` is unsupported"
          return
        }
        inline_fn(cname, stack fn "|", depth + 1)
        if (fn_unsup[cname] != "") {
          fn_unsup[fn] = fn_unsup[cname]
          return
        }
        if (fn_prof[cname] > fn_prof[fn]) fn_prof[fn] = fn_prof[cname]
        off = fn_nloc[fn]
        fn_nloc[fn] += fn_nloc[cname]
        for (ai = 1; ai <= na; ai++) {
          new_n++
          tmp_op[new_n] = 2; tmp_dst[new_n] = off + ai; tmp_lhs[new_n] = call_arg[fn, ci, ai]
          tmp_rhs[new_n] = 0; tmp_bits[new_n] = ((cname, ai) in loc_bits ? loc_bits[cname, ai] : 64)
          tmp_flags[new_n] = 0; tmp_imm[new_n] = 0
        }
        for (k = 1; k <= fn_ninst[cname]; k++) {
          if (ins_op[cname, k] == 21) continue
          new_n++
          tmp_op[new_n] = ins_op[cname, k]
          tmp_dst[new_n] = off + ins_dst[cname, k]
          tmp_lhs[new_n] = off + ins_lhs[cname, k]
          tmp_rhs[new_n] = off + ins_rhs[cname, k]
          tmp_bits[new_n] = ins_bits[cname, k]
          tmp_flags[new_n] = ins_flags[cname, k]
          tmp_imm[new_n] = ins_imm[cname, k]
        }
        new_n++
        tmp_op[new_n] = 2; tmp_dst[new_n] = cdst; tmp_lhs[new_n] = off
        tmp_rhs[new_n] = 0; tmp_bits[new_n] = loc_bits[cname, 0]; tmp_flags[new_n] = 0; tmp_imm[new_n] = 0
      }
    }
    new_n++
    tmp_op[new_n] = ins_op[fn, i]; tmp_dst[new_n] = ins_dst[fn, i]
    tmp_lhs[new_n] = ins_lhs[fn, i]; tmp_rhs[new_n] = ins_rhs[fn, i]
    tmp_bits[new_n] = ins_bits[fn, i]; tmp_flags[new_n] = ins_flags[fn, i]; tmp_imm[new_n] = ins_imm[fn, i]
  }
  fn_ninst[fn] = new_n
  for (j = 1; j <= new_n; j++) {
    ins_op[fn, j] = tmp_op[j]; ins_dst[fn, j] = tmp_dst[j]
    ins_lhs[fn, j] = tmp_lhs[j]; ins_rhs[fn, j] = tmp_rhs[j]
    ins_bits[fn, j] = tmp_bits[j]; ins_flags[fn, j] = tmp_flags[j]; ins_imm[fn, j] = tmp_imm[j]
  }
  fn_ncalls[fn] = 0
}

END {
  finalize_fn(cur_fn)

  if (mode == "list") {
    for (i = 1; i <= fn_count; i++) {
      f = fn_order[i]
      print f "\t" fn_ninst[f] "\tv" fn_prof[f]
    }
    exit 0
  }

  tf = target_fn
  if (!(tf in fn_exists)) {
    sub(/^.*::/, "", tf)
  }
  if (!(tf in fn_exists)) {
    print "UNSUPPORTED:function not found in captured MIR"
    exit 0
  }

  inline_fn(tf, "|", 0)
  if (fn_unsup[tf] != "") {
    print "UNSUPPORTED:" fn_unsup[tf]
    exit 0
  }

  # Parse specs from spec_file
  npre = 0; spec_kind = 0; spec_lo = "0"; spec_hi = "0"
  if (spec_file != "") {
    while ((getline sl < spec_file) > 0) {
      # Precondition: var != 0
      if (match(sl, /[a-zA-Z_][a-zA-Z0-9_]*[ \t]*(!=|≠)[ \t]*0/)) {
        tok = substr(sl, RSTART, RLENGTH); sub(/[ \t]*(!=|≠).*$/, "", tok)
        if ((tf, tok) in fn_param) {
          npre++; pre_k[npre] = 2; pre_a[npre] = fn_param[tf, tok]; pre_b[npre] = 0; pre_lo[npre] = "0"; pre_hi[npre] = "0"
        }
      }
      # Precondition: a % b == 0
      if (match(sl, /[a-zA-Z_][a-zA-Z0-9_]*[ \t]*%[ \t]*[a-zA-Z_][a-zA-Z0-9_]*[ \t]*={1,2}[ \t]*0/)) {
        tok = substr(sl, RSTART, RLENGTH)
        va = tok; sub(/[ \t]*%.*$/, "", va)
        vb = tok; sub(/^.*%[ \t]*/, "", vb); sub(/[ \t]*=.*$/, "", vb)
        if (((tf, va) in fn_param) && ((tf, vb) in fn_param)) {
          npre++; pre_k[npre] = 3; pre_a[npre] = fn_param[tf, va]; pre_b[npre] = fn_param[tf, vb]; pre_lo[npre] = "0"; pre_hi[npre] = "0"
        }
      }
      # Precondition: lo <= var <= hi
      if (match(sl, /[0-9]+[ \t]*<=[ \t]*[a-zA-Z_][a-zA-Z0-9_]*[ \t]*<=[ \t]*[0-9]+/)) {
        tok = substr(sl, RSTART, RLENGTH)
        split(tok, rparts, "<=")
        vname = trim(rparts[2])
        if ((tf, vname) in fn_param) {
          npre++; pre_k[npre] = 1; pre_a[npre] = fn_param[tf, vname]; pre_b[npre] = 0; pre_lo[npre] = trim(rparts[1]); pre_hi[npre] = trim(rparts[3])
        }
      }
      # Precondition: a < b
      if (match(sl, /[a-zA-Z_][a-zA-Z0-9_]*[ \t]*<[ \t]*[a-zA-Z_][a-zA-Z0-9_]*/)) {
        tok = substr(sl, RSTART, RLENGTH)
        split(tok, lparts, "<")
        va = trim(lparts[1]); vb = trim(lparts[2])
        if (((tf, va) in fn_param) && ((tf, vb) in fn_param)) {
          npre++; pre_k[npre] = 4; pre_a[npre] = fn_param[tf, va]; pre_b[npre] = fn_param[tf, vb]; pre_lo[npre] = "0"; pre_hi[npre] = "0"
        }
      }
      # Postcondition: result == K (including negative constants)
      if (spec_kind == 0 && match(sl, /(result|ret|_0)[ \t]*={1,2}[ \t]*-?[0-9]+/)) {
        tok = substr(sl, RSTART, RLENGTH)
        sub(/^.*=[ \t]*/, "", tok)
        spec_kind = 1; spec_lo = tok; spec_hi = tok
      }
      # Postcondition: lo <= result <= hi
      if (spec_kind == 0 && match(sl, /-?[0-9]+[ \t]*<=[ \t]*(result|ret|_0)[ \t]*<=[ \t]*-?[0-9]+/)) {
        tok = substr(sl, RSTART, RLENGTH)
        split(tok, pparts, "<=")
        spec_kind = 2; spec_lo = trim(pparts[1]); spec_hi = trim(pparts[3])
      }
    }
    close(spec_file)
  }

  prof = (profile_override + 0 > 0) ? (profile_override + 0) : fn_prof[tf]
  ov = (overflow_checks == "" ? 1 : overflow_checks + 0)

  print "META " prof " " fn_ninst[tf]
  print "H " prof " " fn_nloc[tf] " " fn_ninst[tf] " " ov " " spec_kind " " npre
  print "S " spec_lo " " spec_hi " " loc_bits[tf, 0]
  for (p = 1; p <= npre; p++) {
    print "P " pre_k[p] " " pre_a[p] " " pre_b[p] " " pre_lo[p] " " pre_hi[p]
  }
  for (i = 1; i <= fn_ninst[tf]; i++) {
    print "I " ins_op[tf, i] " " ins_dst[tf, i] " " ins_lhs[tf, i] " " ins_rhs[tf, i] " " ins_bits[tf, i] " " ins_flags[tf, i] " " ins_imm[tf, i]
  }
}
