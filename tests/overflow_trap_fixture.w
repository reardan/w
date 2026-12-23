/*
Overflow-trap fixture (K2, docs/projects/overflow_trap.md): each case
overflows with values the compiler cannot see, so a --overflow=trap
build must stop in the case's __w_overflow_trap_* helper with 'integer
overflow: <what>', a stack trace naming the case, and exit status 1, on
every target. The case is argv[1]. The overflow_trap_fixture_* targets
below run every case on x86, x64, arm64 (qemu) and wasm, with both
front ends on x86 and x64; assert through 'inspect --disasm' where a
check is and is not emitted (the exemptions: unsigned word types, the
wrap_* intrinsics, '@wrapping', the '# overflow: wrap' comment form,
explicit casts, pointer arithmetic); build the default (--overflow=wrap)
twin, which must wrap as before and be byte-identical with and without
the explicit flag; and compile the constant-expression and '@wrapping'
error fixtures. overflow_trap_fixture_test also compiles the fixture
for x64, arm64 and wasm without running it, so the other back ends'
check emitters are reached under the 'tests' umbrella.
*/
# wbuild: target=overflow_trap_fixture_test tag=tests dep=wv2 dep=wfixture
# wbuild: step="bin/wv2 x86 --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture"
# wbuild: step="bin/overflow_trap_fixture add" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_add (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture sub" expect_status=1 expect_stderr="integer overflow: subtract\nstack trace (most recent call first):\n  at __w_overflow_trap_sub (" expect_stderr="at case_sub (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture mul" expect_status=1 expect_stderr="integer overflow: multiply\nstack trace (most recent call first):\n  at __w_overflow_trap_mul (" expect_stderr="at case_mul (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture neg" expect_status=1 expect_stderr="integer overflow: negate\nstack trace (most recent call first):\n  at __w_overflow_trap_neg (" expect_stderr="at case_neg (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture add_assign" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_add_assign (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture increment" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_increment (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture narrow" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture narrow_unsigned" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_unsigned (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture narrow_char" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_char (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture narrow_return" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_return (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture shift" expect_status=1 expect_stderr="integer overflow: shift count out of range\nstack trace (most recent call first):\n  at __w_overflow_trap_shift (" expect_stderr="at case_shift (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture shift_negative" expect_status=1 expect_stderr="integer overflow: shift count out of range\nstack trace (most recent call first):\n  at __w_overflow_trap_shift (" expect_stderr="at case_shift (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1\nstack trace (most recent call first):\n  at __w_overflow_trap_div (" expect_stderr="at case_div (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture mod" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1\nstack trace (most recent call first):\n  at __w_overflow_trap_div (" expect_stderr="at case_mod (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture audit" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_audit (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture loop" expect_status=1 expect_stderr="loop reached 3" expect_stderr="integer overflow: add\nstack trace" expect_stderr="at case_loop ("
# wbuild: step="bin/overflow_trap_fixture inlined" expect_status=1 expect_stderr="integer overflow: add\nstack trace" expect_stderr="at case_inlined (" reject_stderr="at inlined_sum ("
# wbuild: step="bin/overflow_trap_fixture in_range" expect_stdout="in range: no trap" reject_stderr="integer overflow"
# wbuild: step="bin/overflow_trap_fixture none" expect_stdout="no case ran" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 x86 --streaming --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_streaming"
# wbuild: step="bin/overflow_trap_fixture_streaming add" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_add (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture_streaming mul" expect_status=1 expect_stderr="integer overflow: multiply\nstack trace (most recent call first):\n  at __w_overflow_trap_mul (" expect_stderr="at case_mul (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture_streaming neg" expect_status=1 expect_stderr="integer overflow: negate\nstack trace (most recent call first):\n  at __w_overflow_trap_neg (" expect_stderr="at case_neg (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture_streaming increment" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_increment (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture_streaming narrow" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture_streaming narrow_char" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_char (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture_streaming shift" expect_status=1 expect_stderr="integer overflow: shift count out of range\nstack trace (most recent call first):\n  at __w_overflow_trap_shift (" expect_stderr="at case_shift (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture_streaming div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1\nstack trace (most recent call first):\n  at __w_overflow_trap_div (" expect_stderr="at case_div (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture_streaming audit" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_audit (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture_streaming in_range" expect_stdout="in range: no trap" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_add" expect_stdout="add eax,[esp+8]" expect_stdout="jno" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_mul" expect_stdout="imul eax,[esp+8]" expect_stdout="jno" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_neg" expect_stdout="neg eax" expect_stdout="jno" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_narrow" expect_stdout="movsx ebx,al" expect_stdout="cmp ebx,eax" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_narrow_unsigned" expect_stdout="cmp eax,0xff" expect_stdout="jbe" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_narrow_char" expect_stdout="lea ebx,[eax+0x80]" expect_stdout="cmp ebx,0x17f" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_shift" expect_stdout="cmp eax,0x1f" expect_stdout="jbe" expect_stdout="call" expect_stdout="shl eax,cl"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_div" expect_stdout="test eax,eax" expect_stdout="cmp ebx,-1" expect_stdout="neg eax" expect_stdout="jno" expect_stdout="idiv ebx"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_loop" expect_stdout="add edi,esi" expect_stdout="jno" expect_stdout="add esi,1"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm case_increment" expect_stdout="jno"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm unsigned_word" expect_stdout="add eax,[esp+8]" expect_stdout="imul eax,[esp+8]" expect_stdout="sub eax,[esp+0xc]" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm attribute_form" expect_stdout="add eax,[esp+8]" expect_stdout="imul eax,[esp+8]" expect_stdout="sub eax,[esp+0xc]" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm comment_form" expect_stdout="add eax,[esp+8]" expect_stdout="imul eax,[esp+8]" expect_stdout="sub eax,[esp+0xc]" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm intrinsics" expect_stdout="add eax" expect_stdout="sub eax" expect_stdout="imul eax" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm explicit_casts" expect_stdout="sar eax,0x18" expect_stdout="shr eax,0x18" reject_stdout="cmp" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm pointer_arithmetic" expect_stdout="add eax,[esp+8]" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm constants_fit" expect_stdout="jno" expect_stdout="shl eax,3" expect_stdout="sar eax,2" reject_stdout="cmp" reject_stdout="movsx ebx"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture --disasm constant_stores" expect_stdout="mov byte" expect_stdout="mov word" reject_stdout="cmp" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture_streaming --disasm constant_stores" expect_stdout="mov byte" expect_stdout="mov word" reject_stdout="cmp" reject_stdout="call"
# wbuild: step="cmp bin/overflow_trap_fixture bin/overflow_trap_fixture_streaming"
# wbuild: step="bin/wv2 x86 tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_wrap"
# wbuild: step="bin/overflow_trap_fixture_wrap add" expect_stderr="no trap: -2147483648" reject_stderr="integer overflow"
# wbuild: step="bin/overflow_trap_fixture_wrap narrow" expect_stderr="no trap: -56" reject_stderr="integer overflow"
# wbuild: step="bin/overflow_trap_fixture_wrap div" expect_stderr="no trap: -2147483648" reject_stderr="integer overflow"
# wbuild: step="bin/overflow_trap_fixture_wrap mod" expect_stderr="no trap: 0" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture_wrap --disasm case_add" expect_stdout="add eax,[esp+8]" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture_wrap --disasm case_narrow" reject_stdout="cmp" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture_wrap --disasm case_shift" expect_stdout="shl eax,cl" reject_stdout="cmp" reject_stdout="call"
# wbuild: step="bin/wv2 x86 --overflow=wrap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_wrap_flag"
# wbuild: step="cmp bin/overflow_trap_fixture_wrap bin/overflow_trap_fixture_wrap_flag"
# wbuild: step="bin/wv2 --overflow=trap x86 tests/overflow_trap_fixture.w --overflow=wrap -o bin/overflow_trap_fixture_last_wrap"
# wbuild: step="cmp bin/overflow_trap_fixture_wrap bin/overflow_trap_fixture_last_wrap"
# wbuild: step="bin/wv2 x86 --streaming tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_wrap_streaming"
# wbuild: step="bin/wv2 x86 --streaming --overflow=wrap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_wrap_streaming_flag"
# wbuild: step="cmp bin/overflow_trap_fixture_wrap_streaming bin/overflow_trap_fixture_wrap_streaming_flag"
# wbuild: step="bin/wv2 --overflow=maybe tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_bad" expect_fail expect_stderr="unrecognized option: '--overflow=maybe'"
# wbuild: step="bin/wv2 x86 --div-check=off --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_div_off"
# wbuild: step="bin/overflow_trap_fixture_div_off div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1"
# wbuild: step="bin/overflow_trap_fixture_div_off mod" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1"
# wbuild: step="bin/wv2 x86 --stats --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_stats" expect_stderr="ivopt: loops: 0 pointers: 0 steps: 0" expect_stderr="loops owning registers: " reject_stderr="loops owning registers: 0 "
# wbuild: step="bin/wv2 x86 tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_env" env="W_FLAGS= --overflow=trap "
# wbuild: step="bin/overflow_trap_fixture_env add" expect_status=1 expect_stderr="integer overflow: add"
# wbuild: step="bin/wv2 x86 tests/overflow_trap_fixture.w --overflow=wrap -o bin/overflow_trap_fixture_env_wrap" env="W_FLAGS=--overflow=trap"
# wbuild: step="cmp bin/overflow_trap_fixture_wrap bin/overflow_trap_fixture_env_wrap"
# wbuild: step="bin/wv2 x86 tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_env_blank" env="W_FLAGS= "
# wbuild: step="cmp bin/overflow_trap_fixture_wrap bin/overflow_trap_fixture_env_blank"
# wbuild: step="bin/wfixture bin/wv2 tests/overflow_const_error_fixture.w tests/overflow_const_x86_error_fixture.w tests/overflow_const_negate_error_fixture.w tests/overflow_const_sub_error_fixture.w tests/overflow_const_x86_negate_error_fixture.w tests/overflow_const_wrap_fixture.w tests/overflow_wrapping_global_error_fixture.w tests/overflow_wrapping_prototype_error_fixture.w"
# wbuild: step="bin/wfixture --streaming bin/wv2 tests/overflow_const_error_fixture.w tests/overflow_const_x86_error_fixture.w tests/overflow_const_negate_error_fixture.w tests/overflow_const_sub_error_fixture.w tests/overflow_const_x86_negate_error_fixture.w tests/overflow_const_wrap_fixture.w tests/overflow_wrapping_global_error_fixture.w tests/overflow_wrapping_prototype_error_fixture.w"
# wbuild: step="bin/wv2 x64 --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_cc64"
# wbuild: step="bin/wv2 arm64 --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_cc_arm64"
# wbuild: step="bin/wv2 wasm --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_cc.wasm"
# wbuild: step="bin/wv2 arm64 --streaming --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_cc_arm64_streaming"
# wbuild: step="bin/wv2 wasm --streaming --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_cc_streaming.wasm"
# wbuild: step="cmp bin/overflow_trap_fixture_cc_arm64 bin/overflow_trap_fixture_cc_arm64_streaming"
# wbuild: step="cmp bin/overflow_trap_fixture_cc.wasm bin/overflow_trap_fixture_cc_streaming.wasm"
# wbuild: target=overflow_trap_fixture_x64_test tag=tests_x64 dep=wv2
# wbuild: step="bin/wv2 x64 --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture64"
# wbuild: step="bin/overflow_trap_fixture64 add" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_add (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 sub" expect_status=1 expect_stderr="integer overflow: subtract\nstack trace (most recent call first):\n  at __w_overflow_trap_sub (" expect_stderr="at case_sub (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 mul" expect_status=1 expect_stderr="integer overflow: multiply\nstack trace (most recent call first):\n  at __w_overflow_trap_mul (" expect_stderr="at case_mul (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 neg" expect_status=1 expect_stderr="integer overflow: negate\nstack trace (most recent call first):\n  at __w_overflow_trap_neg (" expect_stderr="at case_neg (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 add_assign" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_add_assign (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 increment" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_increment (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 narrow" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 narrow_unsigned" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_unsigned (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 narrow_char" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_char (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 narrow_return" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_return (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 shift" expect_status=1 expect_stderr="integer overflow: shift count out of range\nstack trace (most recent call first):\n  at __w_overflow_trap_shift (" expect_stderr="at case_shift (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 shift_negative" expect_status=1 expect_stderr="integer overflow: shift count out of range\nstack trace (most recent call first):\n  at __w_overflow_trap_shift (" expect_stderr="at case_shift (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1\nstack trace (most recent call first):\n  at __w_overflow_trap_div (" expect_stderr="at case_div (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 mod" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1\nstack trace (most recent call first):\n  at __w_overflow_trap_div (" expect_stderr="at case_mod (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 audit" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_audit (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64 loop" expect_status=1 expect_stderr="loop reached 3" expect_stderr="integer overflow: add\nstack trace" expect_stderr="at case_loop ("
# wbuild: step="bin/overflow_trap_fixture64 inlined" expect_status=1 expect_stderr="integer overflow: add\nstack trace" expect_stderr="at case_inlined (" reject_stderr="at inlined_sum ("
# wbuild: step="bin/overflow_trap_fixture64 in_range" expect_stdout="in range: no trap" reject_stderr="integer overflow"
# wbuild: step="bin/overflow_trap_fixture64 none" expect_stdout="no case ran" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 x64 --streaming --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture64_streaming"
# wbuild: step="bin/overflow_trap_fixture64_streaming add" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_add (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64_streaming mul" expect_status=1 expect_stderr="integer overflow: multiply\nstack trace (most recent call first):\n  at __w_overflow_trap_mul (" expect_stderr="at case_mul (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64_streaming neg" expect_status=1 expect_stderr="integer overflow: negate\nstack trace (most recent call first):\n  at __w_overflow_trap_neg (" expect_stderr="at case_neg (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64_streaming increment" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_increment (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64_streaming narrow" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64_streaming narrow_char" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_char (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64_streaming shift" expect_status=1 expect_stderr="integer overflow: shift count out of range\nstack trace (most recent call first):\n  at __w_overflow_trap_shift (" expect_stderr="at case_shift (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64_streaming div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1\nstack trace (most recent call first):\n  at __w_overflow_trap_div (" expect_stderr="at case_div (" expect_stderr="at main ("
# wbuild: step="bin/overflow_trap_fixture64_streaming audit" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_audit (" expect_stderr="at main ("
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm case_add" expect_stdout="add rax,[rsp+0x10]" expect_stdout="jno" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm case_mul" expect_stdout="imul rax,[rsp+0x10]" expect_stdout="jno" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm case_narrow" expect_stdout="movsx rbx,al" expect_stdout="cmp rbx,rax" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm case_narrow_char" expect_stdout="lea rbx,[rax+0x80]" expect_stdout="cmp rbx,0x17f" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm case_shift" expect_stdout="cmp rax,0x3f" expect_stdout="jbe" expect_stdout="shl rax,cl"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm case_div" expect_stdout="test rax,rax" expect_stdout="cmp rbx,-1" expect_stdout="neg rax" expect_stdout="jno" expect_stdout="idiv rbx"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm case_increment" expect_stdout="add rsi,1" expect_stdout="jno"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm case_loop" expect_stdout="add r13,r12" expect_stdout="jno" expect_stdout="add r12,1"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm case_inlined" expect_stdout="jno" expect_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm unsigned_word" expect_stdout="add rax,[rsp+0x10]" expect_stdout="imul rax,[rsp+0x10]" expect_stdout="sub rax,[rsp+0x18]" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm attribute_form" expect_stdout="add rax,[rsp+0x10]" expect_stdout="imul rax,[rsp+0x10]" expect_stdout="sub rax,[rsp+0x18]" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm comment_form" expect_stdout="add rax,[rsp+0x10]" expect_stdout="imul rax,[rsp+0x10]" expect_stdout="sub rax,[rsp+0x18]" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm intrinsics" expect_stdout="add rax" expect_stdout="sub rax" expect_stdout="imul rax" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm explicit_casts" reject_stdout="cmp" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64 --disasm constant_stores" expect_stdout="mov byte" expect_stdout="mov word" expect_stdout="mov dword" reject_stdout="cmp" reject_stdout="call"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64_streaming --disasm constant_stores" expect_stdout="mov byte" expect_stdout="mov word" expect_stdout="mov dword" reject_stdout="cmp" reject_stdout="call"
# wbuild: step="cmp bin/overflow_trap_fixture64 bin/overflow_trap_fixture64_streaming"
# wbuild: step="bin/wv2 x64 tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture64_wrap"
# wbuild: step="bin/overflow_trap_fixture64_wrap add" expect_stderr="no trap: -9223372036854775808" reject_stderr="integer overflow"
# wbuild: step="bin/overflow_trap_fixture64_wrap audit" expect_stderr="no trap: -9223372036854775808" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture64_wrap --disasm case_add" expect_stdout="add rax,[rsp+0x10]" reject_stdout="jno" reject_stdout="call"
# wbuild: step="bin/wv2 x64 --overflow=wrap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture64_wrap_flag"
# wbuild: step="cmp bin/overflow_trap_fixture64_wrap bin/overflow_trap_fixture64_wrap_flag"
# wbuild: step="bin/wv2 x64 --div-check=off --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture64_div_off"
# wbuild: step="bin/overflow_trap_fixture64_div_off div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1"
# wbuild: step="bin/wv2 x64 --stats --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture64_stats" expect_stderr="ivopt: loops: 0 pointers: 0 steps: 0" expect_stderr="loops owning registers: " reject_stderr="loops owning registers: 0 "
# wbuild: target=overflow_trap_fixture_arm64_test tag=tests_arm64 dep=wv2 dep=wrun
# wbuild: step="bin/wv2 arm64 --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_arm64"
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 add" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_add (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 sub" expect_status=1 expect_stderr="integer overflow: subtract\nstack trace (most recent call first):\n  at __w_overflow_trap_sub (" expect_stderr="at case_sub (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 mul" expect_status=1 expect_stderr="integer overflow: multiply\nstack trace (most recent call first):\n  at __w_overflow_trap_mul (" expect_stderr="at case_mul (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 neg" expect_status=1 expect_stderr="integer overflow: negate\nstack trace (most recent call first):\n  at __w_overflow_trap_neg (" expect_stderr="at case_neg (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 add_assign" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_add_assign (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 increment" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_increment (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 narrow" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 narrow_unsigned" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_unsigned (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 narrow_char" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_char (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 narrow_return" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow_return (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 shift" expect_status=1 expect_stderr="integer overflow: shift count out of range\nstack trace (most recent call first):\n  at __w_overflow_trap_shift (" expect_stderr="at case_shift (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 shift_negative" expect_status=1 expect_stderr="integer overflow: shift count out of range\nstack trace (most recent call first):\n  at __w_overflow_trap_shift (" expect_stderr="at case_shift (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1\nstack trace (most recent call first):\n  at __w_overflow_trap_div (" expect_stderr="at case_div (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 mod" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1\nstack trace (most recent call first):\n  at __w_overflow_trap_div (" expect_stderr="at case_mod (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 audit" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_audit (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 loop" expect_status=1 expect_stderr="loop reached 3" expect_stderr="integer overflow: add\nstack trace" expect_stderr="at case_loop ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 inlined" expect_status=1 expect_stderr="integer overflow: add\nstack trace"
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 in_range" expect_stdout="in range: no trap" reject_stderr="integer overflow"
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64 none" expect_stdout="no case ran" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 arm64 --streaming --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_arm64_streaming"
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64_streaming add" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_add (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64_streaming mul" expect_status=1 expect_stderr="integer overflow: multiply\nstack trace (most recent call first):\n  at __w_overflow_trap_mul (" expect_stderr="at case_mul (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64_streaming neg" expect_status=1 expect_stderr="integer overflow: negate\nstack trace (most recent call first):\n  at __w_overflow_trap_neg (" expect_stderr="at case_neg (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64_streaming narrow" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type\nstack trace (most recent call first):\n  at __w_overflow_trap_narrow (" expect_stderr="at case_narrow (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64_streaming shift" expect_status=1 expect_stderr="integer overflow: shift count out of range\nstack trace (most recent call first):\n  at __w_overflow_trap_shift (" expect_stderr="at case_shift (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64_streaming div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1\nstack trace (most recent call first):\n  at __w_overflow_trap_div (" expect_stderr="at case_div (" expect_stderr="at main ("
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64_streaming audit" expect_status=1 expect_stderr="integer overflow: add\nstack trace (most recent call first):\n  at __w_overflow_trap_add (" expect_stderr="at case_audit (" expect_stderr="at main ("
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture_arm64 --disasm case_add" expect_stdout="adds x0,x0,x1" expect_stdout="b.vc"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture_arm64 --disasm case_mul" expect_stdout="smulh" expect_stdout="mul x0,x1,x0" expect_stdout="b.eq"
# wbuild: step="bin/wv2 inspect bin/overflow_trap_fixture_arm64 --disasm attribute_form" reject_stdout="adds" reject_stdout="smulh" reject_stdout="b.vc"
# wbuild: step="bin/wv2 arm64 tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_arm64_wrap"
# wbuild: step="bin/wrun arm64 bin/overflow_trap_fixture_arm64_wrap add" expect_stderr="no trap: -9223372036854775808" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 arm64 --overflow=wrap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_arm64_wrap_flag"
# wbuild: step="cmp bin/overflow_trap_fixture_arm64_wrap bin/overflow_trap_fixture_arm64_wrap_flag"
# wbuild: target=overflow_trap_fixture_wasm_test tag=tests_wasm dep=wv2 dep=wrun
# wbuild: step="bin/wv2 wasm --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture.wasm"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm add" expect_status=1 expect_stderr="integer overflow: add"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm sub" expect_status=1 expect_stderr="integer overflow: subtract"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm mul" expect_status=1 expect_stderr="integer overflow: multiply"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm neg" expect_status=1 expect_stderr="integer overflow: negate"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm add_assign" expect_status=1 expect_stderr="integer overflow: add"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm increment" expect_status=1 expect_stderr="integer overflow: add"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm narrow" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm narrow_unsigned" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm narrow_char" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm narrow_return" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm shift" expect_status=1 expect_stderr="integer overflow: shift count out of range"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm shift_negative" expect_status=1 expect_stderr="integer overflow: shift count out of range"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm mod" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm audit" expect_status=1 expect_stderr="integer overflow: add"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm loop" expect_status=1 expect_stderr="loop reached 3" expect_stderr="integer overflow: add"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm inlined" expect_status=1 expect_stderr="integer overflow: add"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm in_range" expect_stdout="in range: no trap" reject_stderr="integer overflow"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture.wasm none" expect_stdout="no case ran" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 wasm --streaming --overflow=trap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_streaming.wasm"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture_streaming.wasm add" expect_status=1 expect_stderr="integer overflow: add"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture_streaming.wasm mul" expect_status=1 expect_stderr="integer overflow: multiply"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture_streaming.wasm neg" expect_status=1 expect_stderr="integer overflow: negate"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture_streaming.wasm narrow" expect_status=1 expect_stderr="integer overflow: value does not fit the destination type"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture_streaming.wasm shift" expect_status=1 expect_stderr="integer overflow: shift count out of range"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture_streaming.wasm div" expect_status=1 expect_stderr="integer overflow: division of the minimum value by -1"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture_streaming.wasm audit" expect_status=1 expect_stderr="integer overflow: add"
# wbuild: step="bin/wv2 wasm tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_wrap.wasm"
# wbuild: step="bin/wrun wasm bin/overflow_trap_fixture_wrap.wasm add" expect_stderr="no trap: -2147483648" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 wasm --overflow=wrap tests/overflow_trap_fixture.w -o bin/overflow_trap_fixture_wrap_flag.wasm"
# wbuild: step="cmp bin/overflow_trap_fixture_wrap.wasm bin/overflow_trap_fixture_wrap_flag.wasm"
# The compiler itself under the flag: built with --overflow=trap it must
# compile w.w to completion (no check fires in the compiler or the
# runtime) and produce the bytes the ordinary compiler produces, with a
# 64-bit and with a 32-bit host word.
# wbuild: target=overflow_self_host_test tag=tests dep=wv2
# wbuild: step="bin/wv2 --overflow=trap x64 w.w -o bin/wv2_trap"
# wbuild: step="bin/wv2_trap x64 w.w -o bin/wv2_trap_out" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 x64 w.w -o bin/wv2_trap_ref"
# wbuild: step="cmp bin/wv2_trap_out bin/wv2_trap_ref"
# wbuild: step="bin/wv2 --overflow=trap x86 w.w -o bin/wv2_trap32"
# wbuild: step="bin/wv2_trap32 x86 w.w -o bin/wv2_trap32_out" reject_stderr="integer overflow"
# wbuild: step="bin/wv2 x86 w.w -o bin/wv2_trap32_ref"
# wbuild: step="cmp bin/wv2_trap32_out bin/wv2_trap32_ref"
# wbuild: step="bin/wv2 inspect bin/wv2_trap --disasm overflow_on" expect_stdout="ret"
import lib.lib


int case_add(int a, int b):
	return a + b


int case_sub(int a, int b):
	return a - b


int case_mul(int a, int b):
	return a * b


int case_neg(int a):
	return -a


int case_add_assign(int a, int b):
	a += b
	return a


int case_increment(int a):
	a++
	return a


int case_narrow(int a):
	int8 small = a
	return small


int case_narrow_unsigned(int a):
	uint8 octet = a
	return octet


int case_narrow_char(int a):
	char c = a
	return c


int8 case_narrow_return(int a):
	return a


int case_shift(int a, int count):
	return a << count


int case_div(int a, int b):
	return a / b


int case_mod(int a, int b):
	return a % b


# The audit's probe: the largest word value plus one, built from pieces
# no fold can see.
int case_audit(int one):
	int x = ~(one << (__word_size__ * 8 - 1))
	x = x + one
	return x


# i and total live in registers across the loop; the sum passes the
# largest word value on the fourth iteration.
int case_loop(int start):
	int total = start
	for i in range(8):
		if (i == 3): print_int(c"loop reached ", i)
		total = total + i
	return total


# Small enough to be inlined: the trap is reported in the caller's frame.
int inlined_sum(int a, int b):
	return a + b


int case_inlined(int a, int b):
	int total = 0
	for i in range(4):
		total = inlined_sum(a, b + i)
	return total


# ---- what keeps wrapping: none of these may contain a check ----

uint unsigned_word(uint a, uint b):
	return (a + b) * b - a


int intrinsics(int a, int b):
	return wrap_mul(wrap_add(a, b), wrap_sub(a, b))


@wrapping
int attribute_form(int a, int b):
	return (a + b) * b - a


int comment_form(int a, int b): # overflow: wrap (the fixture's comment form)
	return (a + b) * b - a


int explicit_casts(int a):
	int8 small = cast(int8, a)
	uint8 octet = cast(uint8, a)
	return small ^ octet


char* pointer_arithmetic(char* p, int n):
	return p + n


# Constant operands that fit, constant shift counts in range and
# constant divisors other than -1 need no check; the arithmetic on the
# parameter does.
int constants_fit(int a):
	int8 small = 100
	uint8 octet = 200
	return small + octet + (a << 3) + (a >> 2) + (1000 * 1000 - 7)


# A constant stored through an element needs no check either, whichever
# front end compiles it: the AST lowering converts the value after the
# parse, so the check is dropped where the constant is emitted
# (code_generator/x86.w, overflow_narrow_const_fits). The targets also
# compare the two front ends' builds of this file byte for byte.
void constant_stores(char* text, uint8* octets, int16* halves, int32* words):
	text[0] = '0'
	text[1] = 200
	text[2] = -100
	octets[0] = 255
	halves[0] = -30000
	halves[1] = 30000
	words[0] = 2000000000
	words[1] = -5


int main(int argc, int argv):
	char** args = cast(char**, argv)
	char* name = c"none"
	if (argc > 1): name = args[1]
	# values no fold can see
	int one = argc - argc + 1
	int top = ~(one << (__word_size__ * 8 - 1))
	int bottom = one << (__word_size__ * 8 - 1)
	int result = cast(int, unsigned_word(top, 3)) ^ intrinsics(top, 3) ^ attribute_form(top, 3) ^ comment_form(top, 3)
	char[16] stored
	constant_stores(&stored[0], cast(uint8*, &stored[4]), cast(int16*, &stored[4]), cast(int32*, &stored[8]))
	result = result ^ explicit_casts(1000 * one) ^ cast(int, pointer_arithmetic(cast(char*, top), 100)) ^ constants_fit(one)
	if (strcmp(name, c"add") == 0): result = case_add(top, one)
	else if (strcmp(name, c"sub") == 0): result = case_sub(bottom, one)
	else if (strcmp(name, c"mul") == 0): result = case_mul(top, 2 * one)
	else if (strcmp(name, c"neg") == 0): result = case_neg(bottom)
	else if (strcmp(name, c"add_assign") == 0): result = case_add_assign(top, one)
	else if (strcmp(name, c"increment") == 0): result = case_increment(top)
	else if (strcmp(name, c"narrow") == 0): result = case_narrow(200 * one)
	else if (strcmp(name, c"narrow_unsigned") == 0): result = case_narrow_unsigned(0 - one)
	else if (strcmp(name, c"narrow_char") == 0): result = case_narrow_char(256 * one)
	else if (strcmp(name, c"narrow_return") == 0): result = case_narrow_return(0 - 129 * one)
	else if (strcmp(name, c"shift") == 0): result = case_shift(one, __word_size__ * 8 * one)
	else if (strcmp(name, c"shift_negative") == 0): result = case_shift(one, 0 - one)
	else if (strcmp(name, c"div") == 0): result = case_div(bottom, 0 - one)
	else if (strcmp(name, c"mod") == 0): result = case_mod(bottom, 0 - one)
	else if (strcmp(name, c"audit") == 0): result = case_audit(one)
	else if (strcmp(name, c"loop") == 0): result = case_loop(top - 4)
	else if (strcmp(name, c"inlined") == 0): result = case_inlined(top - 2, one)
	else if (strcmp(name, c"in_range") == 0):
		result = case_add(top - 1, one) ^ case_sub(bottom + 1, one) ^ case_mul(top / 2, 2) ^ case_neg(bottom + 1)
		result = result ^ case_narrow(0 - 128) ^ case_narrow_unsigned(255) ^ case_narrow_char(255) ^ case_narrow_return(127)
		result = result ^ case_shift(one, __word_size__ * 8 - 1) ^ case_div(bottom + 1, 0 - one) ^ case_mod(bottom, one)
		result = result ^ case_add_assign(top - 1, one) ^ case_increment(top - 1) ^ case_audit(0)
		result = result ^ case_loop(0) ^ case_inlined(one, one)
		println(c"in range: no trap")
		return 0
	else:
		println(c"no case ran")
		return 0
	print_int(c"no trap: ", result)
	return 0
