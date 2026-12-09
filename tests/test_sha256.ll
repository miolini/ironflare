; IronFlare Ring-0 SHA-256 NIST CAVP Test Suite (Pure LLVM IR)
; Exit code: 0 = all NIST vectors matched byte-for-byte; 1..3 = vector failure.

declare void @if_sha256(ptr nocapture readonly, i64, ptr nocapture writeonly)

@msg_empty = private unnamed_addr constant [1 x i8] c"\00"
@exp_empty = private unnamed_addr constant [32 x i8] [
  i8 227, i8 176, i8 196, i8 66,  i8 152, i8 252, i8 28,  i8 20,
  i8 154, i8 251, i8 244, i8 200, i8 153, i8 111, i8 185, i8 36,
  i8 39,  i8 174, i8 65,  i8 228, i8 100, i8 155, i8 147, i8 76,
  i8 164, i8 149, i8 153, i8 27,  i8 120, i8 82,  i8 184, i8 85
]

@msg_abc = private unnamed_addr constant [3 x i8] c"abc"
@exp_abc = private unnamed_addr constant [32 x i8] [
  i8 186, i8 120, i8 22,  i8 191, i8 143, i8 1,   i8 207, i8 234,
  i8 65,  i8 65,  i8 64,  i8 222, i8 93,  i8 174, i8 34,  i8 35,
  i8 176, i8 3,   i8 97,  i8 163, i8 150, i8 23,  i8 122, i8 156,
  i8 180, i8 16,  i8 255, i8 97,  i8 242, i8 0,   i8 21,  i8 173
]

@msg_56 = private unnamed_addr constant [56 x i8] c"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
@exp_56 = private unnamed_addr constant [32 x i8] [
  i8 36,  i8 141, i8 106, i8 97,  i8 210, i8 6,   i8 56,  i8 184,
  i8 229, i8 192, i8 38,  i8 147, i8 12,  i8 62,  i8 96,  i8 57,
  i8 163, i8 60,  i8 228, i8 89,  i8 100, i8 255, i8 33,  i8 103,
  i8 246, i8 236, i8 237, i8 212, i8 25,  i8 219, i8 6,   i8 193
]

define internal i1 @eq32(ptr nocapture readonly %a, ptr nocapture readonly %b) {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %i_next, %cont ]
  %pa = getelementptr inbounds i8, ptr %a, i64 %i
  %pb = getelementptr inbounds i8, ptr %b, i64 %i
  %va = load i8, ptr %pa, align 1
  %vb = load i8, ptr %pb, align 1
  %eq = icmp eq i8 %va, %vb
  br i1 %eq, label %cont, label %diff
cont:
  %i_next = add nuw nsw i64 %i, 1
  %done = icmp eq i64 %i_next, 32
  br i1 %done, label %same, label %loop
same:
  ret i1 true
diff:
  ret i1 false
}

define i32 @main() {
entry:
  %out = alloca [32 x i8], align 32

  ; Vector 1: ""
  call void @if_sha256(ptr @msg_empty, i64 0, ptr %out)
  %ok1 = call i1 @eq32(ptr %out, ptr @exp_empty)
  br i1 %ok1, label %v2, label %fail1

v2:
  ; Vector 2: "abc"
  call void @if_sha256(ptr @msg_abc, i64 3, ptr %out)
  %ok2 = call i1 @eq32(ptr %out, ptr @exp_abc)
  br i1 %ok2, label %v3, label %fail2

v3:
  ; Vector 3: 56-byte boundary (two-block padding)
  call void @if_sha256(ptr @msg_56, i64 56, ptr %out)
  %ok3 = call i1 @eq32(ptr %out, ptr @exp_56)
  br i1 %ok3, label %pass, label %fail3

pass:
  ret i32 0
fail1:
  ret i32 1
fail2:
  ret i32 2
fail3:
  ret i32 3
}
