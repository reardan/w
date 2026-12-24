/*
The default crash report (docs/projects/rust_gap_plan.md W0.2).

Every Linux x86/x64 executable installs this at start-up unless it is
compiled with --no-crash-handler: the compiler auto-imports this file
and routes the entry stub through __w_crash_install before _main
(elf_emit_crash_entry_thunk in code_generator/elf_32.w). A null
dereference, an integer divide by zero or a runaway recursion then
prints

	fatal signal: SIGSEGV (invalid memory reference), pc=0x00000000080492d1, faulting address 0x0000000000000000
	stack trace (most recent call first):
	  at crash_deep (tests/crash_default_null_fixture.w:43)
	  at crash_mid (tests/crash_default_null_fixture.w:47)
	  at main (tests/crash_default_null_fixture.w:51)

instead of dying silently. The handler restores the signal's default
disposition before it prints and then returns, so the faulting
instruction runs again and the process dies of the original signal:
the wait status, WIFSIGNALED and core dumps are exactly what they were
without it (a shell shows 139 for SIGSEGV, 136 for SIGFPE, 132 for
SIGILL, 135 for SIGBUS). The report is purely additive on stderr.

This is the small sibling of lib/crash.w. It adds only the entry code
below and reuses the unwinder and symbolizer of lib/stack_trace.w, which
the container runtime's trap paths already link into every program; it
prints no registers and no build-id and writes no core dump. A program
that wants those imports lib/crash.w and calls crash_handler_install(),
whose handlers replace these; a program that installs its own handlers
for the four signals replaces them the same way. W_CRASH_TRACE=0 in the
environment turns this report off at run time, as it does lib/crash.w's.

Start-up cost: one mmap, one sigaltstack and four rt_sigaction calls.
The mapping is 17 pages of address space (one for the handler's buffers,
16 for the alternate signal stack a stack overflow is reported on);
pages are touched only when a signal arrives, so a run that does not
crash commits none of them.

Handler safety: everything the handler needs lives in that mapping (the
frame buffer, the number scratch, the mincore vector and the SIG_DFL
sigaction), so it never calls malloc: the heap may be the thing that is
corrupt. Every stack probe goes through mincore, as in lib/stack_trace.w.

Threads: lib/thread.w gives every worker its own alternate stack, so a
worker's stack overflow is reported too. A thread made with the raw
thread_create stub has none: its stack overflow still dies silently,
and every other fault is reported from the faulting thread's stack.

The handler entry is an asm block (x86, x64), so --no-asm programs do
not get the report: the compiler leaves this file out for them, as it
does for libraries and objects (--shared, --static, --emit=obj), KVM
cells (--syscall-abi=vmcall) and --wgrind builds, whose checker reports
faults itself (crash_handler_target in compiler/compiler.w).
*/
import lib.stack_trace


int __w_crash_area
int __w_crash_active


# Layout of the mapping at __w_crash_area. The first page holds the
# mincore vector (16 bytes), the number scratch (64), the zeroed SIG_DFL
# sigaction (48), the handler sigaction (48) and from +256 the frame
# buffer (128 frames); the alternate signal stack is the 16 pages
# (65536 bytes) above it. The sizes are literals below: a named constant
# is a data word and a symbol in every program.


# The kernel's entry point for the four signals. i386 passes the classic
# frame [restorer][sig][sigcontext...]; x86-64 passes sig in rdi and the
# ucontext in rdx, whose uc_mcontext (the sigcontext) is at +40. Either
# way the block calls the W body below as (sig, &sigcontext) and returns
# into the kernel's restorer. On x64 one padding word keeps the stack
# 16-byte aligned at the call.
void __w_crash_signal(int sig, int context):
	asm x86:
		"mov eax,[esp+4]"
		"lea ecx,[esp+8]"
		"push eax"
		"push ecx"
		"call body"
		"add esp,8"
		"ret"
		"body: jmp portable"
	asm x64:
		"sub rsp,8"
		"push rdi"
		"lea rax,[rdx+40]"
		"push rax"
		"call body"
		"add rsp,24"
		"ret"
		"body: jmp portable"
	int* dfl = cast(int*, __w_crash_area + 80)
	# Restore the default disposition first: a fault inside this handler,
	# or after it returns, takes the ordinary signal death.
	rt_sigaction(sig, dfl, 0)
	if (__w_crash_active): return;
	__w_crash_active = 1
	# Word indexes into the sigcontext: eip, esp, ebp and cr2 on i386,
	# rip, rsp, rbp and cr2 on x86-64 (debugger/sigcontext.w).
	int* regs = cast(int*, context)
	int ip = 14
	int sp = 7
	int fp = 6
	int cr2 = 21
	if (__word_size__ == 8):
		ip = 16
		sp = 15
		fp = 10
		cr2 = 22
	int pc = regs[ip]
	sp = regs[sp]
	cr2 = regs[cr2]
	st_write_cstr(c"fatal signal: ")
	if (sig == 4): st_write_cstr(c"SIGILL (illegal instruction)")
	else if (sig == 7): st_write_cstr(c"SIGBUS (bus error)")
	else if (sig == 8): st_write_cstr(c"SIGFPE (arithmetic exception)")
	else: st_write_cstr(c"SIGSEGV (invalid memory reference)")
	st_write_cstr(c", pc=")
	st_write_hex(pc)
	if ((sig == 11) || (sig == 7)):
		st_write_cstr(c", faulting address ")
		st_write_hex(cr2)
		# A fault within 64KB of the stack pointer is a push, call or
		# frame setup that ran off the end of the stack.
		if ((sig == 11) && (cr2 - sp > -65536) && (cr2 - sp < 65536)):
			st_write_cstr(c"\nnote: the faulting address is next to the stack pointer: likely a stack overflow")
	st_write_cstr(c"\nstack trace (most recent call first):\n")
	if (st_state == 0): st_init(cast(int, __w_crash_signal))
	st_write_frame(pc)
	int* pcs = cast(int*, __w_crash_area + 256)
	int n = st_unwind(pc, sp, regs[fp], cast(char*, pcs), 128)
	int k = 0
	while (k < n):
		int addr = pcs[k]
		st_write_frame(addr)
		# A recursion repeats one call site: print it once.
		int same = 0
		k = k + 1
		while ((k < n) && (pcs[k] == addr)):
			same = same + 1
			k = k + 1
		if (same > 0):
			st_write_cstr(c"  ... ")
			st_write_dec(same)
			st_write_cstr(c" more at the same call site\n")
	if (n >= 128): st_write_cstr(c"  ... trace truncated\n")
	if (st_unwind_exact == 0):
		st_write_cstr(c"note: part of the trace is heuristic (return-address scan): frames can be missing or stale\n")
	# Returning re-executes the faulting instruction with the default
	# disposition restored: the process dies of the original signal.


# The x86-64 sa_restorer: rt_sigreturn. i386 needs none, the kernel's
# vdso trampoline does the sigreturn.
void __w_crash_restorer():
	asm x64:
		"mov eax,15"
		"syscall"
	return;


# Called by the entry thunk before _main with the address of argv[0]
# (the entry stub's second argument to _main). The environment vector
# follows argv's NULL terminator.
void __w_crash_install(int argv):
	int* p = cast(int*, argv)
	int k = 0
	while (p[k] != 0): k = k + 1
	k = k + 1
	while (p[k] != 0):
		if (st_cstr_eq(p[k], c"W_CRASH_TRACE=0")): return;
		k = k + 1
	int area = mmap(0, 69632, 3, 34) /* RW, PRIVATE|ANONYMOUS */
	if ((area <= 0) && (area >= -4095)): return;
	__w_crash_area = area
	if (st_mincore_vec == 0): st_mincore_vec = cast(char*, area)
	if (st_scratch == 0): st_scratch = cast(char*, area + 16)
	# stack_t {ss_sp, ss_flags, ss_size}; without it SA_ONSTACK is
	# ignored and only the stack-overflow report is lost.
	int* act = cast(int*, area + 128)
	act[0] = area + 4096
	act[2] = 65536
	sys_sigaltstack(cast(int, act), 0)
	# struct sigaction {handler, flags, restorer, mask}: SA_ONSTACK, and
	# on x86-64 SA_SIGINFO | SA_RESTORER (the kernel refuses a handler
	# without a restorer there).
	act[0] = cast(int, __w_crash_signal)
	act[1] = 0x08000000
	act[2] = 0
	if (__word_size__ == 8):
		act[1] = 0x0c000004
		act[2] = cast(int, __w_crash_restorer)
	# SIGILL (4), SIGBUS (7), SIGFPE (8) and SIGSEGV (11), one per byte.
	int signals = 0x0b080704
	while (signals != 0):
		rt_sigaction(signals & 255, act, 0)
		signals = signals >> 8
