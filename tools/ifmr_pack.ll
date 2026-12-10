; IronFlare Native IFMR v1 Binary Packer & Benchmark Generator (Pure LLVM IR)
;
; Modes:
;   1. Text-to-IFMR: ifmr-pack <out.ifmr>
;      Reads text directives from stdin:
;        H <prof> <nloc> <ninst> <ovchk> <skind> <npre>
;        S <spec_lo> <spec_hi> <bits>
;        P <kind> <la> <lb> <lo> <hi>
;        I <op> <dst> <lhs> <rhs> <bits> <flags> <imm>
;      Writes exact packed IFMR v1 binary to <out.ifmr>.
;   2. Benchmark chain generator: ifmr-pack --chain <n_ops> <out.ifmr>
;      Writes a valid n_ops checked_add chain verifying `_0 == n_ops` in < 1 ms.

%struct.MirHeader  = type { i32, i32, i32, i32, i32, i32, i32, i32 }
%struct.MirSpec    = type { i64, i64, i64 }
%struct.MirPrecond = type { i32, i32, i32, i32, i64, i64 }
%struct.MirInst    = type { i32, i32, i32, i32, i32, i32, i64 }

declare ptr  @fopen(ptr nocapture readonly, ptr nocapture readonly)
declare i64  @fwrite(ptr nocapture readonly, i64, i64, ptr nocapture)
declare i32  @fclose(ptr nocapture)
declare i32  @scanf(ptr nocapture readonly, ...)
declare i64  @strtoll(ptr nocapture readonly, ptr, i32)

@mode_wb = private unnamed_addr constant [3 x i8] c"wb\00"
@fmt_tag = private unnamed_addr constant [4 x i8] c" %c\00"
@fmt_h   = private unnamed_addr constant [18 x i8] c"%u %u %u %u %u %u\00"
@fmt_s   = private unnamed_addr constant [15 x i8] c"%lld %lld %llu\00"
@fmt_p   = private unnamed_addr constant [21 x i8] c"%u %u %u %lld %lld\00\00\00"
@fmt_i   = private unnamed_addr constant [24 x i8] c"%u %u %u %u %u %u %lld\00\00"

define internal i32 @gen_chain(i64 %n_ops, ptr %out_path) {
entry:
  %fp = call ptr @fopen(ptr %out_path, ptr @mode_wb)
  %ok = icmp ne ptr %fp, null
  br i1 %ok, label %write_hdr, label %fail

write_hdr:
  %hdr = alloca %struct.MirHeader, align 8
  %spec = alloca %struct.MirSpec, align 8
  %inst = alloca %struct.MirInst, align 8

  %n32 = trunc i64 %n_ops to i32
  %tot = add i32 %n32, 3

  %h0 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 0
  %h1 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 1
  %h2 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 2
  %h3 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 3
  %h4 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 4
  %h5 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 5
  %h6 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 6
  %h7 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 7
  store i32 1380795977, ptr %h0, align 4 ; "IFMR"
  store i32 1,          ptr %h1, align 4
  store i32 1,          ptr %h2, align 4
  store i32 2,          ptr %h3, align 4
  store i32 %tot,       ptr %h4, align 4
  store i32 1,          ptr %h5, align 4
  store i32 1,          ptr %h6, align 4
  store i32 0,          ptr %h7, align 4
  %w0 = call i64 @fwrite(ptr %hdr, i64 32, i64 1, ptr %fp)

  %s0 = getelementptr inbounds %struct.MirSpec, ptr %spec, i64 0, i32 0
  %s1 = getelementptr inbounds %struct.MirSpec, ptr %spec, i64 0, i32 1
  %s2 = getelementptr inbounds %struct.MirSpec, ptr %spec, i64 0, i32 2
  store i64 %n_ops, ptr %s0, align 8
  store i64 %n_ops, ptr %s1, align 8
  store i64 64,     ptr %s2, align 8
  %w1 = call i64 @fwrite(ptr %spec, i64 24, i64 1, ptr %fp)

  %i0 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 0
  %i1 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 1
  %i2 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 2
  %i3 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 3
  %i4 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 4
  %i5 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 5
  %i6 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 6

  ; _0 = 0
  store i32 1,  ptr %i0, align 4
  store i32 0,  ptr %i1, align 4
  store i32 0,  ptr %i2, align 4
  store i32 0,  ptr %i3, align 4
  store i32 64, ptr %i4, align 4
  store i32 0,  ptr %i5, align 4
  store i64 0,  ptr %i6, align 8
  %w2 = call i64 @fwrite(ptr %inst, i64 32, i64 1, ptr %fp)

  ; _1 = 1
  store i32 1,  ptr %i1, align 4
  store i64 1,  ptr %i6, align 8
  %w3 = call i64 @fwrite(ptr %inst, i64 32, i64 1, ptr %fp)

  ; _0 = checked_add(_0, _1) x n_ops
  store i32 3,  ptr %i0, align 4
  store i32 0,  ptr %i1, align 4
  store i32 0,  ptr %i2, align 4
  store i32 1,  ptr %i3, align 4
  store i32 64, ptr %i4, align 4
  store i32 0,  ptr %i5, align 4
  store i64 0,  ptr %i6, align 8
  %has_ops = icmp sgt i64 %n_ops, 0
  br i1 %has_ops, label %loop, label %emit_ret

loop:
  %k = phi i64 [ 0, %write_hdr ], [ %k_next, %loop ]
  %wk = call i64 @fwrite(ptr %inst, i64 32, i64 1, ptr %fp)
  %k_next = add nuw nsw i64 %k, 1
  %done = icmp eq i64 %k_next, %n_ops
  br i1 %done, label %emit_ret, label %loop

emit_ret:
  store i32 21, ptr %i0, align 4
  store i32 0,  ptr %i1, align 4
  store i32 0,  ptr %i2, align 4
  store i32 0,  ptr %i3, align 4
  %wr = call i64 @fwrite(ptr %inst, i64 32, i64 1, ptr %fp)
  %cl = call i32 @fclose(ptr %fp)
  ret i32 0

fail:
  ret i32 1
}

define internal i32 @pack_stdin(ptr %out_path) {
entry:
  %fp = call ptr @fopen(ptr %out_path, ptr @mode_wb)
  %ok = icmp ne ptr %fp, null
  br i1 %ok, label %allocs, label %fail

allocs:
  %tag  = alloca i8, align 1
  %hdr  = alloca %struct.MirHeader, align 8
  %spec = alloca %struct.MirSpec, align 8
  %pre  = alloca %struct.MirPrecond, align 8
  %inst = alloca %struct.MirInst, align 8
  br label %read_tag

read_tag:
  %n = call i32 (ptr, ...) @scanf(ptr @fmt_tag, ptr %tag)
  %got = icmp eq i32 %n, 1
  br i1 %got, label %dispatch, label %done

dispatch:
  %t = load i8, ptr %tag, align 1
  switch i8 %t, label %read_tag [
    i8 72, label %do_h ; 'H'
    i8 83, label %do_s ; 'S'
    i8 80, label %do_p ; 'P'
    i8 73, label %do_i ; 'I'
  ]

do_h:
  %h0 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 0
  %h1 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 1
  %h2 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 2
  %h3 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 3
  %h4 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 4
  %h5 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 5
  %h6 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 6
  %h7 = getelementptr inbounds %struct.MirHeader, ptr %hdr, i64 0, i32 7
  store i32 1380795977, ptr %h0, align 4
  store i32 1,          ptr %h1, align 4
  %nh = call i32 (ptr, ...) @scanf(ptr @fmt_h, ptr %h2, ptr %h3, ptr %h4, ptr %h5, ptr %h6, ptr %h7)
  %wh = call i64 @fwrite(ptr %hdr, i64 32, i64 1, ptr %fp)
  br label %read_tag

do_s:
  %s0 = getelementptr inbounds %struct.MirSpec, ptr %spec, i64 0, i32 0
  %s1 = getelementptr inbounds %struct.MirSpec, ptr %spec, i64 0, i32 1
  %s2 = getelementptr inbounds %struct.MirSpec, ptr %spec, i64 0, i32 2
  %ns = call i32 (ptr, ...) @scanf(ptr @fmt_s, ptr %s0, ptr %s1, ptr %s2)
  %ws = call i64 @fwrite(ptr %spec, i64 24, i64 1, ptr %fp)
  br label %read_tag

do_p:
  %p0 = getelementptr inbounds %struct.MirPrecond, ptr %pre, i64 0, i32 0
  %p1 = getelementptr inbounds %struct.MirPrecond, ptr %pre, i64 0, i32 1
  %p2 = getelementptr inbounds %struct.MirPrecond, ptr %pre, i64 0, i32 2
  %p3 = getelementptr inbounds %struct.MirPrecond, ptr %pre, i64 0, i32 3
  %p4 = getelementptr inbounds %struct.MirPrecond, ptr %pre, i64 0, i32 4
  %p5 = getelementptr inbounds %struct.MirPrecond, ptr %pre, i64 0, i32 5
  store i32 0, ptr %p3, align 4
  %np = call i32 (ptr, ...) @scanf(ptr @fmt_p, ptr %p0, ptr %p1, ptr %p2, ptr %p4, ptr %p5)
  %wp = call i64 @fwrite(ptr %pre, i64 32, i64 1, ptr %fp)
  br label %read_tag

do_i:
  %i0 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 0
  %i1 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 1
  %i2 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 2
  %i3 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 3
  %i4 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 4
  %i5 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 5
  %i6 = getelementptr inbounds %struct.MirInst, ptr %inst, i64 0, i32 6
  %ni = call i32 (ptr, ...) @scanf(ptr @fmt_i, ptr %i0, ptr %i1, ptr %i2, ptr %i3, ptr %i4, ptr %i5, ptr %i6)
  %wi = call i64 @fwrite(ptr %inst, i64 32, i64 1, ptr %fp)
  br label %read_tag

done:
  %cl = call i32 @fclose(ptr %fp)
  ret i32 0

fail:
  ret i32 1
}

define i32 @main(i32 %argc, ptr %argv) {
entry:
  %ok2 = icmp sge i32 %argc, 2
  br i1 %ok2, label %chk_chain, label %err

chk_chain:
  %p1 = getelementptr inbounds ptr, ptr %argv, i64 1
  %a1 = load ptr, ptr %p1, align 8
  %c0 = load i8, ptr %a1, align 1
  %is_dash = icmp eq i8 %c0, 45
  br i1 %is_dash, label %chain_mode, label %pack_mode

chain_mode:
  %ok4 = icmp sge i32 %argc, 4
  br i1 %ok4, label %do_chain, label %err
do_chain:
  %p2 = getelementptr inbounds ptr, ptr %argv, i64 2
  %p3 = getelementptr inbounds ptr, ptr %argv, i64 3
  %a2 = load ptr, ptr %p2, align 8
  %a3 = load ptr, ptr %p3, align 8
  %n_ops = call i64 @strtoll(ptr %a2, ptr null, i32 10)
  %rc1 = call i32 @gen_chain(i64 %n_ops, ptr %a3)
  ret i32 %rc1

pack_mode:
  %rc2 = call i32 @pack_stdin(ptr %a1)
  ret i32 %rc2

err:
  ret i32 1
}
