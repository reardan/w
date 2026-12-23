/*
wdbg: in-process debugger for W programs.

The target file is compiled into an executable mmap buffer (the same
model as repl.w) and its main() is called directly. Signal handlers are
installed first: every int3 the compiler emits for a 'debugger' statement
(and every breakpoint wdbg patches into the buffer) lands in wdbg_trap,
which drops into an interactive command loop on stdin. Fatal signals
(SIGSEGV, SIGILL, SIGBUS, SIGFPE) enter the same loop for post-mortem
inspection.

Execution control:
	c / continue      resume the debuggee
	s / step          run to the next source line, entering calls
	n / next          run to the next source line, stepping over calls
	si / stepi        execute one machine instruction
	fin / finish      run until the current function returns
	q / quit          exit wdbg
An empty line repeats the previous command.

Breakpoints (patched int3 bytes with the original byte remembered):
	b / break <t>     set a breakpoint; t = function | line | file:line
	tb / tbreak <t>   one-shot breakpoint, deleted when hit
	condition <n> [<expr>]  stop breakpoint n only when <expr> is true
	                  (no expr clears it); evaluated fresh on every hit
	                  with the same in-process compiler print uses
	ignore <n> <count>  skip the next <count> eligible (condition-true)
	                  hits of breakpoint n before it actually stops
	log <t> <expr>    logpoint: like break, but eligible hits print
	                  "logpoint n hit h: expr = value" and auto-continue
	                  instead of stopping (combine with condition/ignore
	                  on the same slot number)
	log <t> <message> a message with {expr} parts prints each expr's
	                  value in place: log 12 i={i} sum={sum} prints
	                  "logpoint n hit h: i=3 sum=3"; {{ and }} are braces
	disable <n>       keep breakpoint n's settings but stop arming it
	enable <n>        arm a disabled breakpoint again
	                  (enable/disable without n: every breakpoint)
	watch <x|addr>    software watchpoint on a variable's word: while any
	                  exist, resumes single-step statement-by-statement
	                  and stop with an old -> new report on change (slow)
	d / delete <n>    delete breakpoint n; d w <n> deletes watchpoint n
	                  (no argument: delete everything)
	i b               list breakpoints (with condition/ignore/hit counts
	                  and log expressions when set); i w lists watchpoints

Inspection:
	inspect <path>   bounded read-only JSON inspection (name.field or name.*)
	p / print <x>     local/arg/global by name, or compile and run any
	                  W expression in-process (globals and calls work)
	set <x> <v>       write a local, argument or global
	x <addr|name> [n] dump n memory words (addresses probed via /dev/null
	                  writes, so bad pointers cannot crash wdbg)
	bt / backtrace    heuristic stack unwind through return addresses
	f / frame [n]     select frame n (bt numbers); up / down move by one.
	                  print, set, x and info locals/args then address the
	                  selected frame's variables
	st / stack        raw words at the trapped esp
	r / registers     the trapped register file
	l / line          current location (function, file:line)
	list [line]       source listing around the stop
	disas [t] [n]     disassemble n instructions at t (an address or a
	                  function name; no target: the current function,
	                  with => marking the stop). Every 'si' stop also
	                  shows the surrounding instructions automatically;
	                  'disas on' extends that to every stop, 'disas off'
	                  turns it back off
	i locals|args|breakpoints|registers|functions|files

Stepping is driven by the x86 trap flag in the signal frame's eflags:
returning from the handler with TF set raises the next SIGTRAP after one
instruction, and the handler keeps stepping until the source line changes
(step/next/finish consult the recorded line table and the trapped esp).

usage: wdbg <file.w> [--break_start] [--break_end]
   or: w --debug <file.w> [--break_start] [--break_end]
   or: wdbg --attach <pid> [file.w]   (control a running process via ptrace)

--break_start traps before the debuggee's main runs; --break_end traps
after it returns. End of input on stdin continues execution, so piped
command scripts cannot hang the debuggee.

--attach <pid> attaches to an already-running process instead of starting
one (debugger/attach.w). Passing the program's source as well lets attach
mode symbolize addresses; without it, attach runs in raw-address mode.
The recompile that builds the tables must match the binary: a binary
built with --inline needs `wdbg --inline --attach <pid> file.w`, one
built with --no-inline `wdbg --no-inline --attach <pid> file.w`, one
built with --no-dce `wdbg --no-dce --attach <pid> file.w` (and a
breakpoint on a small callee of an inlining binary -- tiny leaves are
inlined by default -- is reached only through the out-of-line body,
since its calls were emitted in place).

This file is the whole debugger as a library around wdbg_main();
debugger/debugger.w wraps it as the standalone wdbg binary and w.w
dispatches to it for --debug.
*/
import compiler.compiler
import lib.args
import lib.line_edit
import lib.signal
import structures.string
import repl.core
import repl.scan
import debugger.sigcontext
import debugger.registers
import debugger.memory
import debugger.lines
import debugger.frames
import debugger.symbols
import debugger.locals
import debugger.inspect
import debugger.breakpoints
import debugger.watchpoints
import debugger.eval
import debugger.disas
import debugger.attach


# 1 in wdbg when the debuggee may run threads (repl_threads_enable): every
# debuggee thread can stop, one at a time (repl_host_enter). The REPL
# leaves it 0: its main thread owns the compiler between entries.
int dbg_thread_stops


# Stepping state machine, consumed by the SIGTRAP handler.
const int dbg_step_none = 0
const int dbg_step_insn = 1
const int dbg_step_line_mode = 2
const int dbg_step_over = 3
const int dbg_step_finish = 4

int dbg_step_mode
int dbg_step_line   /* source line at the step's start */
int dbg_step_file   /* source file index at the step's start */
int dbg_step_esp    /* esp at the step's start (frame depth) */
int dbg_step_stack  /* compile-time stack words at the start statement */
int dbg_step_fstart /* enclosing function range at the step's start */
int dbg_step_fend
int dbg_step_count
int dbg_rearm_bp   /* breakpoint to re-arm after one single-step, or -1 */
int dbg_fatal_stop /* 1 while stopped on a fatal signal: no resuming */

char* dbg_last_command


# Read one command line from stdin with line editing and history on a
# tty; returns its length, -1 on EOF, -2 when discarded with Ctrl-C.
int wdbg_read_command(char* buf, int size):
	return line_edit_read(c"wdbg> ", buf, size, 0)


# A bare name: the tokenizer's identifier byte classes (ASCII plus UTF-8
# lead bytes, #287) with continuation bytes allowed after the first.
int dbg_is_identifier(char* s):
	if (is_ident_start_byte(s[0]) == 0): return 0
	int i = 1
	while (s[i]):
		int c = s[i] & 255
		if ((is_ident_part_byte(c) == 0) && ((c < 128) || (c > 191))): return 0
		i = i + 1
	return 1


void wdbg_print_register(char* name, int value):
	print(name)
	print(c": ")
	char* h = hex_word(value)
	println(h)
	free(h)


void wdbg_print_registers(int context):
	if (__word_size__ == 8):
		wdbg_print_register(c"rax", ctx_reg(context, sigcontext_eax()))
		wdbg_print_register(c"rcx", ctx_reg(context, sigcontext_ecx()))
		wdbg_print_register(c"rdx", ctx_reg(context, sigcontext_edx()))
		wdbg_print_register(c"rbx", ctx_reg(context, sigcontext_ebx()))
		wdbg_print_register(c"rsp", ctx_reg(context, sigcontext_esp()))
		wdbg_print_register(c"rbp", ctx_reg(context, sigcontext_ebp()))
		wdbg_print_register(c"rsi", ctx_reg(context, sigcontext_esi()))
		wdbg_print_register(c"rdi", ctx_reg(context, sigcontext_edi()))
		wdbg_print_register(c"r8", ctx_reg(context, sigcontext_r8))
		wdbg_print_register(c"r9", ctx_reg(context, sigcontext_r9))
		wdbg_print_register(c"r10", ctx_reg(context, sigcontext_r10))
		wdbg_print_register(c"r11", ctx_reg(context, sigcontext_r11))
		wdbg_print_register(c"r12", ctx_reg(context, sigcontext_r12))
		wdbg_print_register(c"r13", ctx_reg(context, sigcontext_r13))
		wdbg_print_register(c"r14", ctx_reg(context, sigcontext_r14))
		wdbg_print_register(c"r15", ctx_reg(context, sigcontext_r15))
		wdbg_print_register(c"rip", ctx_reg(context, sigcontext_eip()))
		wdbg_print_register(c"eflags", ctx_reg(context, sigcontext_eflags()))
		return;
	wdbg_print_register(c"eax", ctx_reg(context, sigcontext_eax()))
	wdbg_print_register(c"ecx", ctx_reg(context, sigcontext_ecx()))
	wdbg_print_register(c"edx", ctx_reg(context, sigcontext_edx()))
	wdbg_print_register(c"ebx", ctx_reg(context, sigcontext_ebx()))
	wdbg_print_register(c"esp", ctx_reg(context, sigcontext_esp()))
	wdbg_print_register(c"ebp", ctx_reg(context, sigcontext_ebp()))
	wdbg_print_register(c"esi", ctx_reg(context, sigcontext_esi()))
	wdbg_print_register(c"edi", ctx_reg(context, sigcontext_edi()))
	wdbg_print_register(c"eip", ctx_reg(context, sigcontext_eip()))
	wdbg_print_register(c"eflags", ctx_reg(context, sigcontext_eflags()))


void wdbg_print_stack(int context):
	int esp = ctx_esp(context)
	for i in range(16):
		int slot = esp + i * __word_size__
		dbg_print_hex(slot)
		print(c": ")
		if (dbg_mem_readable(slot, __word_size__)):
			char* hv = hex_word(dbg_mem_read_word(slot))
			println(hv)
			free(hv)
		else: println(c"<unreadable>")


# "function (file:line)" for an absolute statement address.
void dbg_announce_location(int addr):
	print(dbg_function_name(addr))
	print(c" (")
	dbg_print_file_line(addr)
	println(c")")


# 1 when v looks like a return address: the bytes before it decode as one
# of the compiler's call forms (call *eax, or call rel32 in asm stubs).
int dbg_looks_like_return(int v):
	if (dbg_in_debuggee(v - 2)):
		if ((bp_read_byte(v - 2) == 255) & (bp_read_byte(v - 1) == 208)): return 1
	if (dbg_in_debuggee(v - 5)):
		if (bp_read_byte(v - 5) == 232): return 1
	return 0


# ---------------------------------------------------------------------------
# Frame list and selection (the list itself: debugger/frames.w).
#
# At every stop the stack is scanned once (heuristically, through
# plausible return addresses) into the frame list. The scan ends at the
# debuggee's entry function; its own return address points into wdbg
# itself and is recognized by the same call-site byte check.


# 1 when v looks like a return address into wdbg's own image: readable
# memory just before it that decodes as the compiler's call *reg form.
int dbg_looks_like_wdbg_return(int v):
	if (dbg_in_debuggee(v)): return 0
	if (dbg_mem_readable(v - 2, 2) == 0): return 0
	return (bp_read_byte(v - 2) == 255) & (bp_read_byte(v - 1) == 208)


void dbg_frames_compute(int context, int stop_addr):
	dbg_fr_reset()
	int esp = ctx_esp(context)
	dbg_fr_store(stop_addr, dbg_fr_stop_base(esp, dbg_in_debuggee(stop_addr), stop_addr))
	int main_at = dbg_function_at(sym_address(c"main"))
	int outermost = (dbg_function_at(stop_addr) == main_at)
	int i = 0
	while ((i < 2048) && (dbg_fr_count < dbg_fr_max)):
		int slot = esp + i * __word_size__
		if (dbg_mem_readable(slot, __word_size__) == 0): return;
		int v = dbg_mem_read_word(slot)
		if (outermost):
			# Only the entry function's own base is missing: its return
			# address is the first plausible wdbg call site on the stack
			if (dbg_looks_like_wdbg_return(v)):
				dbg_fr_set_last_base(slot)
				return;
		else if (dbg_in_debuggee(v)):
			if (dbg_looks_like_return(v)):
				# v's slot is the previous frame's function entry esp
				dbg_fr_set_last_base(slot)
				dbg_fr_store(v - 1, 0)
				if (dbg_function_at(v - 1) == main_at): outermost = 1
		i = i + 1


# The selected frame's pc: the stop address for frame 0, the address
# inside the calling statement for older frames.
int dbg_sel_pc(int stop_addr):
	if ((dbg_fr_sel <= 0) || (dbg_fr_sel >= dbg_fr_count)):
		return stop_addr
	return dbg_fr_pc_at(dbg_fr_sel)


# esp at the selected frame's statement boundary, or 0 when the frame's
# base or line info is unknown (locals cannot be addressed then).
int dbg_sel_esp(int context):
	if ((dbg_fr_sel <= 0) || (dbg_fr_sel >= dbg_fr_count)): return ctx_esp(context)
	int pc = dbg_fr_pc_at(dbg_fr_sel)
	return dbg_fr_statement_esp(dbg_fr_base_at(dbg_fr_sel), dbg_in_debuggee(pc), pc)


void dbg_frame_announce(int n):
	dbg_fr_announce_number(n)
	dbg_announce_location(dbg_fr_pc_at(n))


void dbg_frame_select(int context, int n):
	dbg_fr_sel = n
	dbg_frame_announce(n)
	dbg_print_source_at(dbg_fr_pc_at(n))
	if (n > 0):
		if (dbg_sel_esp(context) == 0):
			println(c"(frame base unknown: locals are not addressable here)")


# frame [n]: select a frame (no argument: show the selected frame).
void dbg_frame_command(int context, char* arg):
	int n = dbg_fr_sel
	if (arg[0] != 0):
		n = atoi(arg)
		if ((n < 0) || (n >= dbg_fr_count)):
			print(c"no frame ")
			println(arg)
			return;
	dbg_frame_select(context, n)


# Heuristic backtrace over the stored frame list.
void dbg_backtrace():
	int k = 0
	while (k < dbg_fr_count):
		dbg_frame_announce(k)
		k = k + 1


void dbg_examine(int addr, int count):
	for i in range(count):
		int slot = addr + i * __word_size__
		dbg_print_hex(slot)
		print(c": ")
		if (dbg_mem_readable(slot, __word_size__)):
			char* hv = hex_word(dbg_mem_read_word(slot))
			println(hv)
			free(hv)
		else:
			println(c"<unreadable>")
			return;


# print <arg>: locals and args by name first, then defined globals, then
# the expression compiler. pc/esp describe the selected frame.
# A thread_local's symbol value is an offset in the per-thread block, so
# its address on the stopped thread comes from compiled code (the stop
# runs on that thread). 0 when the expression did not compile or run.
int dbg_thread_local_address(char* name, int pc, int esp):
	char* prefix = strjoin(c"cast(int, &", name)
	char* expr = strjoin(prefix, c")")
	free(prefix)
	int addr = dbg_eval_call(expr, pc, esp)
	free(expr)
	if (dbg_eval_ok == 0): return 0
	return addr


void dbg_print_command(int pc, int esp, char* arg):
	if (arg[0] == 0):
		println(c"usage: print <name | expression>")
		return;
	if (dbg_is_identifier(arg)):
		int note = dbg_local_find(arg, pc)
		if (note >= 0):
			dbg_print_local(note, esp)
			return;
		int g = dbg_global_find(arg)
		if (g >= 0):
			if (dbg_sym_symtype(g) != 2):
				int addr = dbg_sym_address(g)
				if (sym_is_thread_local(dbg_sym_data(g))):
					addr = dbg_thread_local_address(arg, pc, esp)
					if (addr == 0): return;
				print(arg)
				print(c" = ")
				dbg_print_typed_value(addr, dbg_sym_type(g))
				put_char(10)
				return;
	dbg_eval(arg, pc, esp)


# A raw word written into a checked owner or borrow would bypass the
# ownership state the checker proved (#713): refuse it.
int dbg_set_checked(int type):
	if (safe_session_type_checked(type, 0) == 0): return 0
	println(c"set: checked variables cannot be written by the debugger; their ownership state would go stale")
	return 1


# set <name> <value>: writes a local, argument or global word.
void dbg_set_command(int pc, int esp, char* arg):
	char* value_text = dbg_split_word(arg)
	if ((arg[0] == 0) || (value_text[0] == 0)):
		println(c"usage: set <name> <value>")
		return;
	int v = dbg_number(value_text)
	int note = dbg_local_find(arg, pc)
	if (note >= 0):
		if (dbg_set_checked(dbg_local_type(note))): return;
		int addr = dbg_local_runtime_addr(note, esp)
		if (dbg_mem_readable(addr, __word_size__) == 0):
			println(c"variable is not addressable here")
			return;
		dbg_mem_write_word(addr, v)
		dbg_print_local(note, esp)
		return;
	int g = dbg_global_find(arg)
	if (g >= 0):
		if (dbg_sym_symtype(g) != 2):
			if (dbg_set_checked(dbg_sym_type(g))): return;
			int target = dbg_sym_address(g)
			if (sym_is_thread_local(dbg_sym_data(g))):
				target = dbg_thread_local_address(arg, pc, esp)
				if (target == 0): return;
			dbg_mem_write_word(target, v)
			print(arg)
			print(c" = ")
			dbg_print_typed_value(target, dbg_sym_type(g))
			put_char(10)
			return;
	print(c"unknown variable: ")
	println(arg)


# watch <name | address>: record the variable's storage word (in the
# selected frame, for locals) for the software watch scan.
void dbg_watch_command(int pc, int esp, char* arg):
	if (arg[0] == 0):
		println(c"usage: watch <name | address>")
		return;
	int addr = 0
	int note = -1
	if (((arg[0] >= '0') && (arg[0] <= '9')) || (arg[0] == '-')): addr = dbg_number(arg)
	else:
		note = dbg_local_find(arg, pc)
		if (note >= 0): addr = dbg_local_runtime_addr(note, esp)
		else:
			int g = dbg_global_find(arg)
			if ((g < 0) | (dbg_sym_symtype(g) == 2)):
				print(c"unknown variable: ")
				println(arg)
				return;
			addr = dbg_sym_address(g)
			# The stopped thread's copy (watched like any word)
			if (sym_is_thread_local(dbg_sym_data(g))): addr = dbg_thread_local_address(arg, pc, esp)
	if (dbg_mem_readable(addr, __word_size__) == 0):
		println(c"address is not readable")
		return;
	int w = dbg_watch_add(arg, addr)
	if (w < 0): return;
	dbg_watch_describe(w)
	put_char(10)
	if (note >= 0):
		println(c"(watches this frame's stack slot: meaningless after the function returns)")
	println(c"(software watchpoints single-step the program: expect a slowdown)")


# Source file index at stop_addr, or -1 when unknown: what a bare line
# number resolves against for break/tbreak/log targets.
int dbg_current_file(int stop_addr):
	if (dbg_in_debuggee(stop_addr) == 0): return -1
	int entry = dbg_find_line(stop_addr - code_offset)
	if (entry < 0): return -1
	return dbg_line_file(entry)


# condition <n> [<expr>]: set or clear breakpoint n's stop condition.
void dbg_condition_command(char* arg):
	char* rest = dbg_split_word(arg)
	if (arg[0] == 0):
		println(c"usage: condition <n> [<expr>]")
		return;
	int n = atoi(arg) - 1
	if ((n < 0) || (n >= bp_used)):
		println(c"no such breakpoint")
		return;
	if (bp_addr(n) == 0):
		println(c"no such breakpoint")
		return;
	bp_set_condition(n, rest)
	print(c"breakpoint ")
	dbg_print_dec(n + 1)
	if (rest[0] == 0): println(c": condition cleared")
	else: println(c": condition set")


# ignore <n> <count>: skip the next <count> eligible (condition-true)
# hits of breakpoint n before it actually stops.
void dbg_ignore_command(char* arg):
	char* count_text = dbg_split_word(arg)
	if ((arg[0] == 0) || (count_text[0] == 0)):
		println(c"usage: ignore <n> <count>")
		return;
	int n = atoi(arg) - 1
	if ((n < 0) || (n >= bp_used)):
		println(c"no such breakpoint")
		return;
	if (bp_addr(n) == 0):
		println(c"no such breakpoint")
		return;
	int count = dbg_number(count_text)
	if (count < 0): count = 0
	bp_set_ignore(n, count)
	print(c"breakpoint ")
	dbg_print_dec(n + 1)
	print(c": will ignore the next ")
	dbg_print_dec(count)
	println(c" eligible hits")


# enable/disable [<n>]: re-arm or disarm breakpoint n (all without n),
# keeping its condition, ignore count, log text and hit count.
void dbg_enable_command(char* arg, int disabled):
	if (arg[0] == 0):
		int i = 0
		while (i < bp_used):
			if (bp_addr(i) != 0): bp_set_disabled(i, disabled)
			i = i + 1
		if (disabled): println(c"all breakpoints disabled")
		else: println(c"all breakpoints enabled")
		return;
	int n = atoi(arg) - 1
	if ((n < 0) || (n >= bp_used)):
		println(c"no such breakpoint")
		return;
	if (bp_addr(n) == 0):
		println(c"no such breakpoint")
		return;
	bp_set_disabled(n, disabled)
	print(c"breakpoint ")
	dbg_print_dec(n + 1)
	if (disabled): println(c": disabled")
	else: println(c": enabled")


# log <function | line | file:line> <expr>: like 'break', but the new
# slot is a logpoint - eligible hits print <expr> and auto-continue.
void dbg_log_command(int current_file, char* arg):
	char* expr = dbg_split_word(arg)
	if ((arg[0] == 0) || (expr[0] == 0)):
		println(c"usage: log <function | line | file:line> <expr>")
		return;
	int addr = bp_resolve_target(arg, current_file)
	if (addr == 0): return;
	int slot = bp_add(addr, 0)
	if (slot < 0): return;
	bp_set_log(slot, expr)
	bp_describe(slot)
	put_char(10)


# x <addr|name> [count]
void dbg_examine_command(int pc, int esp, char* arg):
	char* count_text = dbg_split_word(arg)
	if (arg[0] == 0):
		println(c"usage: x <address | name> [count]")
		return;
	int addr = 0
	if (((arg[0] >= '0') && (arg[0] <= '9')) || (arg[0] == '-')): addr = dbg_number(arg)
	else:
		int note = dbg_local_find(arg, pc)
		if (note >= 0): addr = dbg_mem_read_word(dbg_local_runtime_addr(note, esp))
		else:
			int g = dbg_global_find(arg)
			if (g < 0):
				print(c"unknown name: ")
				println(arg)
				return;
			if (dbg_sym_symtype(g) == 2): addr = dbg_sym_address(g)
			else: addr = dbg_mem_read_word(dbg_sym_address(g))
	int count = 8
	if (count_text[0] != 0): count = dbg_number(count_text)
	if (count < 1): count = 1
	if (count > 1024): count = 1024
	dbg_examine(addr, count)


void dbg_list_command(int stop_addr, char* arg):
	if (dbg_in_debuggee(stop_addr) == 0):
		println(c"no line info (address is outside the debuggee)")
		return;
	int entry = dbg_find_line(stop_addr - code_offset)
	if (entry < 0):
		println(c"no line info recorded")
		return;
	int current = dbg_line_line(entry)
	int center = current
	if (arg[0] != 0): center = dbg_number(arg)
	dbg_print_source_range(dbg_file_name(dbg_line_file(entry)), center - 5, center + 5, current)


# pc/esp describe the selected frame (used by info locals/args).
void dbg_info_command(int context, int pc, int esp, char* arg):
	char* rest = dbg_split_word(arg)
	if ((strcmp(arg, c"b") == 0) | (strcmp(arg, c"breakpoints") == 0)): bp_list()
	else if ((strcmp(arg, c"r") == 0) | (strcmp(arg, c"registers") == 0)):
		wdbg_print_registers(context)
	else if ((strcmp(arg, c"l") == 0) | (strcmp(arg, c"locals") == 0)):
		dbg_print_frame_vars(pc, esp, 'L')
	else if ((strcmp(arg, c"a") == 0) | (strcmp(arg, c"args") == 0)):
		dbg_print_frame_vars(pc, esp, 'A')
	else if ((strcmp(arg, c"w") == 0) | (strcmp(arg, c"watchpoints") == 0)): dbg_watch_list()
	else if ((strcmp(arg, c"f") == 0) | (strcmp(arg, c"functions") == 0)): dbg_print_functions()
	else if (strcmp(arg, c"files") == 0):
		int i = 0
		while (i < debug_file_count):
			println(str_from_cstr(cast(char*, load_ptr(debug_files + i * __word_size__))))
			i = i + 1
	else: println(c"info topics: breakpoints watchpoints registers locals args functions files")


# ---------------------------------------------------------------------------
# 'repl' command: full REPL entries at the stop, on the shared engine
# (repl/core.w via debugger/eval.w). Everything the REPL prompt accepts
# works here -- multi-line blocks, persistent helper definitions,
# imports -- with the stopped frame's locals and arguments bound around
# every entry, exactly like 'p'. Definitions persist for the rest of the
# wdbg session. ':end' (or end of input) returns to the wdbg prompt.

char* dbg_repl_line


# Read one line into dbg_repl_line; returns its length or -1 on EOF/^C.
int dbg_repl_read_line(char* prompt):
	if (dbg_repl_line == 0): dbg_repl_line = cast(char*, malloc(4096))
	return line_edit_read(prompt, dbg_repl_line, 4096, 0)


int dbg_repl_line_blank():
	int i = 0
	while (dbg_repl_line[i] == 9): i = i + 1
	return dbg_repl_line[i] == 0


# Read one entry (possibly several lines) into entry; returns 0 when the
# mode should end (end of input). Continuation rules follow the REPL's
# reader (repl.w): a line whose last significant character is ':' opens a
# block that ends at the next blank line, and unbalanced brackets, an
# open block comment or an open string literal keep the entry going
# regardless of blank lines. No auto-indent: wdbg scripts (and hands at
# its prompt) type their own tabs.
int dbg_repl_read_entry(string_builder* entry):
	string_clear(entry)
	repl_scan_reset()
	int r = dbg_repl_read_line(c"w> ")
	if (r == -1): return 0
	if (r == -2):
		return 1 /* Ctrl-C discards: the empty entry is a no-op */
	string_append(entry, dbg_repl_line)
	repl_scan_line(dbg_repl_line)
	int block_mode = (repl_scan_last_char == ':')
	int open_state = repl_scan_open()
	while (block_mode | open_state):
		r = dbg_repl_read_line(c".. ")
		if (r == -1):
			return 1 /* end of input finishes the entry */
		if (r == -2):
			string_clear(entry)
			return 1
		if (block_mode & (open_state == 0) & dbg_repl_line_blank()):
			return 1 /* a blank line ends the block entry */
		string_append_char(entry, 10)
		string_append(entry, dbg_repl_line)
		repl_scan_line(dbg_repl_line)
		if (repl_scan_last_char == ':'): block_mode = 1
		open_state = repl_scan_open()
	return 1


# The repl sub-prompt: evaluate entries at the selected frame until :end
# or end of input. A bare expression echoes "= value" like 'p'.
void dbg_repl_mode(int pc, int esp):
	println(c"repl mode: entries run at this stop and definitions persist; :end returns to wdbg")
	string_builder* entry = string_new()
	while (1):
		if (dbg_repl_read_entry(entry) == 0): break
		if (string_equals(entry, c":end")): break
		if (entry.length == 0): continue
		if (repl_scan_string):
			# The tokenizer cannot recover from an unterminated string
			println(c"unterminated string literal, entry discarded")
			continue
		if (dbg_eval_entry(entry.data, pc, esp)):
			if (dbg_eval_echo_type >= 0):
				print(c"= ")
				dbg_print_int_value(dbg_eval_value)
				put_char(10)
	string_free(entry)


void dbg_help():
	println(c"execution:")
	println(c"  c/continue  s/step  n/next  si/stepi  fin/finish  q/quit")
	println(c"breakpoints:")
	println(c"  b/break <function | line | file:line>   tb/tbreak <target>")
	println(c"  condition <n> [<expr>]   ignore <n> <count>")
	println(c"  log <target> <expr> (logpoint: prints and auto-continues)")
	println(c"  log <target> <message with {expr} parts> (templated logpoint)")
	println(c"  disable [n]   enable [n] (keep settings, stop/start arming)")
	println(c"  watch <name | address> (software watchpoint; slow while set)")
	println(c"  d/delete [n]   d w [n]   i b / i w (list)")
	println(c"inspection:")
	println(c"  p/print <name | expression>   set <name> <value>")
	println(c"  inspect <name.field | name.*> (bounded read-only JSON data display)")
	println(c"  repl (full REPL entries at the stop: definitions persist, :end returns)")
	println(c"  x <addr | name> [count]   bt/backtrace   st/stack")
	println(c"  f/frame [n]   up   down   (select the frame p/set/x/info use)")
	println(c"  r/registers   l/line   list [line]")
	println(c"  disas [addr | function] [count]   disas on|off (context at stops)")
	println(c"  i locals | args | breakpoints | registers | functions | files")
	println(c"an empty line repeats the previous command")


# Configure the resume: step mode bookkeeping, the trap flag when
# stepping, and the one-step re-arm dance when a disarmed breakpoint sits
# at the resume address.
void dbg_prepare_resume(int context, int stop_addr, int mode):
	dbg_step_mode = mode
	dbg_step_count = 0
	dbg_step_esp = ctx_esp(context)
	dbg_step_line = -1
	dbg_step_file = -1
	dbg_step_stack = -1
	dbg_step_fstart = 0
	dbg_step_fend = 0
	if (dbg_in_debuggee(stop_addr)):
		int entry = dbg_find_line(stop_addr - code_offset)
		if (entry >= 0):
			dbg_step_line = dbg_line_line(entry)
			dbg_step_file = dbg_line_file(entry)
			dbg_step_stack = dbg_line_stack(entry)
		int f = dbg_function_at(stop_addr)
		if (f >= 0):
			dbg_step_fstart = dbg_sym_address(f)
			dbg_step_fend = dbg_step_fstart + dbg_sym_size(f)
	int bp = bp_find(ctx_eip(context))
	if (bp >= 0):
		bp_disarm(bp)
		dbg_rearm_bp = bp
		ctx_set_trap_flag(context)
	else if (mode != dbg_step_none): ctx_set_trap_flag(context)
	# Live watchpoints turn every resume into a single-step scan
	if (dbg_watch_live() > 0): ctx_set_trap_flag(context)


# Interactive command loop. Returning resumes the debuggee.
void wdbg_command_loop(int context, int stop_addr):
	if (dbg_thread_stops && (repl_gettid() != getpid())):
		print(c"[thread ")
		dbg_print_dec(repl_gettid())
		println(c"]")
	dbg_frames_compute(context, stop_addr)
	char* command = cast(char*, malloc(256))
	while (1):
		int n = wdbg_read_command(command, 256)
		if (n == -2):
			continue /* Ctrl-C: fresh prompt, do not repeat the last command */
		if (n < 0):
			println(c"(end of input: continuing)")
			free(command)
			if (dbg_fatal_stop): exit(1)
			return;
		if (n == 0):
			if (dbg_last_command == 0): continue
			strcpy(command, dbg_last_command)
		else:
			if (dbg_last_command == 0): dbg_last_command = cast(char*, malloc(256))
			strcpy(dbg_last_command, command)

		char* arg = dbg_split_word(command)
		int resume_mode = -1

		if ((strcmp(command, c"c") == 0) | (strcmp(command, c"continue") == 0)):
			resume_mode = dbg_step_none
		else if ((strcmp(command, c"s") == 0) | (strcmp(command, c"step") == 0)):
			resume_mode = dbg_step_line_mode
		else if ((strcmp(command, c"n") == 0) | (strcmp(command, c"next") == 0)):
			resume_mode = dbg_step_over
		else if ((strcmp(command, c"si") == 0) | (strcmp(command, c"stepi") == 0)):
			resume_mode = dbg_step_insn
		else if ((strcmp(command, c"fin") == 0) | (strcmp(command, c"finish") == 0)):
			resume_mode = dbg_step_finish
		else if ((strcmp(command, c"q") == 0) | (strcmp(command, c"quit") == 0)):
			repl_cleanup()
			exit(0)
		else if ((strcmp(command, c"r") == 0) | (strcmp(command, c"registers") == 0)):
			wdbg_print_registers(context)
		else if ((strcmp(command, c"st") == 0) | (strcmp(command, c"stack") == 0)):
			wdbg_print_stack(context)
		else if ((strcmp(command, c"l") == 0) | (strcmp(command, c"line") == 0) | (strcmp(command, c"where") == 0)):
			dbg_announce_location(dbg_sel_pc(stop_addr))
		else if (strcmp(command, c"list") == 0): dbg_list_command(dbg_sel_pc(stop_addr), arg)
		else if ((strcmp(command, c"disas") == 0) | (strcmp(command, c"disassemble") == 0)):
			dbg_disas_command(dbg_sel_pc(stop_addr), arg)
		else if ((strcmp(command, c"b") == 0) | (strcmp(command, c"break") == 0) | (strcmp(command, c"tb") == 0) | (strcmp(command, c"tbreak") == 0)):
			int temp = 0
			if ((command[0] == 't') && (command[1] == 'b')): temp = 1
			if (strcmp(command, c"tbreak") == 0): temp = 1
			int addr = bp_resolve_target(arg, dbg_current_file(stop_addr))
			if (addr != 0):
				int slot = bp_add(addr, temp)
				if (slot >= 0):
					bp_describe(slot)
					put_char(10)
		else if (strcmp(command, c"condition") == 0): dbg_condition_command(arg)
		else if (strcmp(command, c"ignore") == 0): dbg_ignore_command(arg)
		else if (strcmp(command, c"log") == 0): dbg_log_command(dbg_current_file(stop_addr), arg)
		else if (strcmp(command, c"disable") == 0): dbg_enable_command(arg, 1)
		else if (strcmp(command, c"enable") == 0): dbg_enable_command(arg, 0)
		else if ((strcmp(command, c"d") == 0) | (strcmp(command, c"delete") == 0)):
			if ((arg[0] == 0) | (strcmp(arg, c"all") == 0)):
				bp_delete_all()
				dbg_watch_delete_all()
				println(c"all breakpoints and watchpoints deleted")
			else:
				char* wnum = dbg_split_word(arg)
				if ((strcmp(arg, c"w") == 0) | (strcmp(arg, c"watch") == 0)):
					if (wnum[0] == 0):
						dbg_watch_delete_all()
						println(c"all watchpoints deleted")
					else: dbg_watch_delete(atoi(wnum) - 1)
				else: bp_delete(atoi(arg) - 1)
		else if ((strcmp(command, c"i") == 0) | (strcmp(command, c"info") == 0)):
			dbg_info_command(context, dbg_sel_pc(stop_addr), dbg_sel_esp(context), arg)
		else if ((strcmp(command, c"bt") == 0) | (strcmp(command, c"backtrace") == 0)):
			dbg_backtrace()
		else if ((strcmp(command, c"f") == 0) | (strcmp(command, c"frame") == 0)):
			dbg_frame_command(context, arg)
		else if ((strcmp(command, c"up") == 0) | (strcmp(command, c"down") == 0)):
			int frame = dbg_fr_step(1 - 2 * (command[0] == 'd'))
			if (frame >= 0): dbg_frame_select(context, frame)
		else if ((strcmp(command, c"p") == 0) | (strcmp(command, c"print") == 0)):
			dbg_print_command(dbg_sel_pc(stop_addr), dbg_sel_esp(context), arg)
		else if (strcmp(command, c"inspect") == 0):
			dbg_inspect_command(arg, dbg_sel_pc(stop_addr), dbg_sel_esp(context))
		else if (strcmp(command, c"repl") == 0):
			dbg_repl_mode(dbg_sel_pc(stop_addr), dbg_sel_esp(context))
		else if (strcmp(command, c"set") == 0):
			dbg_set_command(dbg_sel_pc(stop_addr), dbg_sel_esp(context), arg)
		else if (strcmp(command, c"x") == 0):
			dbg_examine_command(dbg_sel_pc(stop_addr), dbg_sel_esp(context), arg)
		else if (strcmp(command, c"watch") == 0):
			dbg_watch_command(dbg_sel_pc(stop_addr), dbg_sel_esp(context), arg)
		else if ((strcmp(command, c"h") == 0) | (strcmp(command, c"help") == 0) | (strcmp(command, c"?") == 0)):
			dbg_help()
		else: println(c"unknown command; type 'help' for the command list")

		if (resume_mode >= 0):
			if (dbg_fatal_stop):
				println(c"cannot resume after a fatal signal: exiting")
				exit(1)
			# A 'debugger' statement is a whole one-byte statement that has
			# already executed, leaving eip at the next statement's start.
			# Stepping from it only moves the reported position there.
			if ((resume_mode == dbg_step_line_mode) || (resume_mode == dbg_step_over)):
				int reip = ctx_eip(context)
				if (dbg_in_debuggee(reip)):
					int rentry = dbg_find_line(reip - code_offset)
					if (rentry >= 0):
						if (reip == code_offset + dbg_line_addr(rentry)):
							int sentry = -1
							if (dbg_in_debuggee(stop_addr)):
								sentry = dbg_find_line(stop_addr - code_offset)
							int same = 0
							if (sentry >= 0):
								if ((dbg_line_line(rentry) == dbg_line_line(sentry)) & (dbg_line_file(rentry) == dbg_line_file(sentry))):
									same = 1
							if (same == 0):
								stop_addr = reip
								dbg_frames_compute(context, stop_addr)
								dbg_announce_location(stop_addr)
								dbg_print_source_at(stop_addr)
								if (dbg_disas_auto): dbg_disas_show_context(stop_addr)
								continue
			dbg_prepare_resume(context, stop_addr, resume_mode)
			free(command)
			return;


# Announce a stop, reset the stepping state and enter the command loop.
void wdbg_stop_loop(int context, int stop_addr):
	dbg_step_mode = dbg_step_none
	ctx_clear_trap_flag(context)
	wdbg_command_loop(context, stop_addr)


# Stop conditions for the stepping modes, evaluated once per instruction.
#
# The frame base (esp at the enclosing function's entry, where its return
# address sits) anchors everything: it is dbg_step_esp + 4 * the recorded
# stack depth of the starting statement, it never changes while the frame
# is live, and every statement boundary in the frame has the exact esp
# frame_base - 4 * that statement's recorded depth. Comparing esp against
# it separates this frame from callees (deeper), recursive instances
# (different base) and callers (shallower), without frame pointers.
int dbg_step_should_stop(int context, int eip):
	if (dbg_step_mode == dbg_step_insn): return 1
	if (dbg_in_debuggee(eip) == 0):
		return 0 /* inside wdbg itself (e.g. between --break_start and main) */
	int entry = dbg_find_line(eip - code_offset)
	if (entry < 0):
		return 0 /* runtime asm stubs have no line info */
	int esp = ctx_esp(context)
	int frame_base = dbg_step_esp
	if (dbg_step_stack >= 0): frame_base = dbg_step_esp + dbg_step_stack * __word_size__

	if (dbg_step_mode == dbg_step_finish): return esp > frame_base

	# step/next only stop at exact statement starts: local addressing is
	# only accurate there, and every jump target is one. Returning from a
	# call lands mid-statement and glides on to the next boundary.
	if (eip != code_offset + dbg_line_addr(entry)): return 0
	if ((dbg_line_line(entry) == dbg_step_line) & (dbg_line_file(entry) == dbg_step_file)): return 0
	if (dbg_step_mode == dbg_step_over):
		if (dbg_step_fstart == 0):
			return 1 /* unknown starting frame: behave like step */
		if (esp > frame_base):
			return 1 /* returned past the starting frame */
		if ((eip >= dbg_step_fstart) && (eip < dbg_step_fend)):
			if (esp == frame_base - dbg_line_stack(entry) * __word_size__):
				return 1 /* a statement boundary of the starting frame */
		return 0
	return 1


# A log text with a '{' is a message template rather than one expression.
int dbg_log_is_template(char* text):
	int i = 0
	while (text[i]):
		if (text[i] == '{'): return 1
		i = i + 1
	return 0


# Print a template's literal text with each {expr} replaced by its value
# ({{ and }} print braces; an unclosed '{' prints as text). Sets
# dbg_eval_ok to 0 when any part failed to compile.
void dbg_log_template(char* text, int addr, int esp):
	int ok = 1
	int i = 0
	while (text[i]):
		int c = text[i]
		if ((c == '{') && (text[i + 1] == '{')):
			put_char('{')
			i = i + 2
		else if ((c == '}') && (text[i + 1] == '}')):
			put_char('}')
			i = i + 2
		else if (c == '{'):
			int end = i + 1
			while ((text[end] != 0) && (text[end] != '}')): end = end + 1
			if (text[end] == 0):
				print(text + i)
				i = end
			else:
				char* expr = cast(char*, malloc(end - i))
				int k = 0
				while (k < end - i - 1):
					expr[k] = text[i + 1 + k]
					k = k + 1
				expr[k] = 0
				int v = dbg_eval_call(expr, addr, esp)
				if (dbg_eval_ok): dbg_print_dec(v)
				else:
					print(c"<failed to compile: ")
					print(expr)
					print(c">")
					ok = 0
				free(expr)
				i = end + 1
		else:
			put_char(c)
			i = i + 1
	put_char(10)
	dbg_eval_ok = ok


# A logpoint's eligible hit: evaluate its expression (or fill its message
# template) and print one line, never entering the command loop. Sets
# dbg_eval_ok like dbg_eval_call (0 on a compile error) so the caller can
# decide whether to keep auto-continuing or fail closed and stop.
void dbg_log_report(int bp, int addr, int esp):
	print(c"logpoint ")
	dbg_print_dec(bp + 1)
	print(c" hit ")
	dbg_print_dec(bp_hits(bp))
	print(c": ")
	if (dbg_log_is_template(bp_log_expr(bp))):
		dbg_log_template(bp_log_expr(bp), addr, esp)
		return;
	print(bp_log_expr(bp))
	print(c" = ")
	int v = dbg_eval_call(bp_log_expr(bp), addr, esp)
	if (dbg_eval_ok):
		dbg_print_int_value(v)
		put_char(10)
	else: println(c"<failed to compile>")


# SIGTRAP handler: breakpoints and 'debugger' statements arrive as int3
# (trapno 3, eip past the int3 byte); trap-flag single-steps arrive as
# debug exceptions (trapno 1, eip exact). Returning resumes the debuggee
# through the kernel's sigreturn path. context points at the sigcontext;
# the arch-specific entry shims below compute it.
void wdbg_trap_stop(int sig, int context);


void wdbg_trap(int sig, int context):
	# A thread an entry started trapped ('debugger' or a breakpoint): the
	# command loop and its nested entries belong to the main thread, which
	# may be compiling or reading input right now (#713).
	if (repl_threads_enabled && (dbg_thread_stops == 0) && (repl_gettid() != getpid())):
		# #878: the command loop and stdin belong to the main thread, so
		# park this thread and hand control back to the prompt rather than
		# ending the process. A 'debugger' statement traps as int3 with eip
		# past the byte, so returning from the handler resumes cleanly;
		# eip-1 is the int3 address for frame/line lookup.
		int pc = ctx_eip(context)
		if (ctx_trapno(context) == 3): pc = pc - 1
		if (repl_thread_park(pc, ctx_esp(context), sig)): return;
		# The spawning entry never returned to the prompt (it is still
		# running, most likely joining this thread), so there is nowhere to
		# hand the stop: fail closed as before #878 rather than deadlock.
		println(c"debugger: stop in a thread started by an entry whose spawning entry is still running (it may be joining the thread); the stop cannot be handed to the prompt; exiting")
		exit(128 + sig)
	if (dbg_thread_stops == 0):
		wdbg_trap_stop(sig, context)
		return;
	repl_host_enter()
	wdbg_trap_stop(sig, context)
	repl_host_leave((ctx_eflags(context) & 256) != 0)


void wdbg_trap_stop(int sig, int context):
	# Mirrors the trapped sigcontext into the register seam's in-process
	# read path (debugger/registers.w), so any seam consumer sees the same
	# registers this handler is about to work with. Purely additive: every
	# call below still threads 'context' explicitly, unchanged.
	dbg_reg_context = context
	int eip = ctx_eip(context)

	# One instruction has executed since a breakpoint was resumed: put its
	# int3 back before anything else happens
	if (dbg_rearm_bp >= 0):
		bp_arm(dbg_rearm_bp)
		dbg_rearm_bp = -1

	if (ctx_trapno(context) == 3):
		int addr = eip - 1
		int bp = bp_find(addr)
		if (bp >= 0):
			# Restore the original byte and rewind eip so it executes
			bp_disarm(bp)
			ctx_set_eip(context, addr)
			bp_hit_increment(bp)

			# Gate the stop: condition -> ignore count -> logpoint. A
			# condition that fails to compile fails closed (stops, with
			# a diagnostic) rather than silently never stopping.
			int stop = 1
			if (bp_condition(bp) != 0):
				int cv = dbg_eval_call(bp_condition(bp), addr, ctx_esp(context))
				if (dbg_eval_ok == 0):
					print(c"condition on breakpoint ")
					dbg_print_dec(bp + 1)
					println(c" failed to compile: stopping unconditionally")
					stop = 1
				else: stop = cv != 0
			if (stop):
				if (bp_ignore(bp) > 0):
					bp_set_ignore(bp, bp_ignore(bp) - 1)
					stop = 0
			if (stop):
				if (bp_is_log(bp)):
					dbg_log_report(bp, addr, ctx_esp(context))
					# a log expression compile error falls through to
					# stop, so a broken logpoint is visible once
					# instead of silently spinning forever
					if (dbg_eval_ok): stop = 0
			if (stop == 0):
				# Same re-arm dance 'c' uses to resume over an armed
				# breakpoint: rewinds eip already happened above, so
				# this just re-establishes the one-step re-arm and any
				# live-watchpoint single-stepping before returning.
				dbg_prepare_resume(context, addr, dbg_step_none)
				return;

			print(c"hit ")
			bp_describe(bp)
			put_char(10)
			if (bp_is_temp(bp)): bp_delete(bp)
			dbg_print_source_at(addr)
			if (dbg_disas_auto): dbg_disas_show_context(addr)
			wdbg_stop_loop(context, addr)
			return;
		# A thread that trapped on a breakpoint another thread's stop then
		# deleted waited for the lock with the original byte back in
		# place: run that instruction, there is no stop.
		char* trapped = cast(char*, addr)
		if (dbg_thread_stops && ((trapped[0] & 255) != 204)):
			ctx_set_eip(context, addr)
			return;
		# A compiled-in 'debugger' statement (or --break_start/--break_end)
		print(c"breakpoint hit at eip=")
		char* h = hex_word(eip)
		println(h)
		free(h)
		dbg_announce_location(addr)
		dbg_print_source_at(addr)
		if (dbg_disas_auto): dbg_disas_show_context(addr)
		wdbg_stop_loop(context, addr)
		return;

	# Single-step trap. The watchpoint scan comes first: at every
	# statement boundary compare each watched word with its remembered
	# value and stop on the first change, whatever mode is stepping.
	if (dbg_watch_live() > 0):
		if (dbg_in_debuggee(eip)):
			int wentry = dbg_find_line(eip - code_offset)
			if (wentry >= 0):
				if (eip == code_offset + dbg_line_addr(wentry)):
					int w = dbg_watch_check()
					if (w >= 0):
						dbg_watch_report(w)
						dbg_announce_location(eip)
						dbg_print_source_at(eip)
						if (dbg_disas_auto): dbg_disas_show_context(eip)
						wdbg_stop_loop(context, eip)
						return;
	if (dbg_step_mode == dbg_step_none):
		if (dbg_watch_live() > 0):
			# 'continue' with watchpoints: keep scanning until execution
			# returns past the resume point into wdbg itself
			if (dbg_in_debuggee(eip)):
				ctx_set_trap_flag(context)
				return;
			if (ctx_esp(context) <= dbg_step_esp):
				ctx_set_trap_flag(context)
				return;
		# The step only existed to re-arm a breakpoint: full speed again
		ctx_clear_trap_flag(context)
		return;
	dbg_step_count = dbg_step_count + 1
	if (dbg_step_count > 500000):
		println(c"step: no source boundary found: continuing")
		dbg_step_mode = dbg_step_none
		if (dbg_watch_live() == 0): ctx_clear_trap_flag(context)
		return;
	# Returning past the debuggee's main into wdbg itself ends the step
	if (dbg_in_debuggee(eip) == 0):
		if (ctx_esp(context) > dbg_step_esp):
			println(c"(step left the debuggee: continuing)")
			dbg_step_mode = dbg_step_none
			ctx_clear_trap_flag(context)
			return;
	if (dbg_step_should_stop(context, eip)):
		if (dbg_step_mode == dbg_step_finish):
			# The function returned; execution is mid-statement at the call
			# site, where local addressing would be off by the words the
			# call pushed. Report the value, then glide to the next
			# statement boundary like a step.
			print(c"value returned = ")
			dbg_print_int_value(ctx_eax(context))
			put_char(10)
			dbg_prepare_resume(context, eip, dbg_step_line_mode)
			dbg_step_esp = ctx_esp(context)
			ctx_set_trap_flag(context)
			return;
		dbg_announce_location(eip)
		dbg_print_source_at(eip)
		# Instruction stepping means instruction-level display: 'si' stops
		# always show the surrounding instructions; other stops only after
		# 'disas on' (source-level stepping stays quiet by default).
		if ((dbg_step_mode == dbg_step_insn) | dbg_disas_auto): dbg_disas_show_context(eip)
		wdbg_stop_loop(context, eip)
		return;
	ctx_set_trap_flag(context)


# Fatal signal handler: announce, inspect, never resume. The exception
# is a fault inside an expression or entry the command loop is
# evaluating: the shared engine's fault window is active then, and
# repl_fault reports the signal and long-jumps back into repl_eval,
# which rolls the failed entry back and returns to the wdbg prompt
# instead of wedging the session in a post-mortem stop.
void wdbg_fatal(int sig, int context):
	if (repl_fault_window_mine()): repl_fault(sig, context)
	# A fault on a debuggee thread waits for another thread's stop to end
	if (dbg_thread_stops): repl_host_enter()
	dbg_reg_context = context
	dbg_fatal_stop = 1
	dbg_fault_banner(c"fatal signal: ", sig, context)
	dbg_announce_location(ctx_eip(context))
	dbg_print_source_at(ctx_eip(context))
	if (dbg_disas_auto): dbg_disas_show_context(ctx_eip(context))
	wdbg_command_loop(context, ctx_eip(context))
	println(c"cannot resume after a fatal signal: exiting")
	exit(1)


# ---------------------------------------------------------------------------
# Signal delivery shims.
#
# The classic-frame (i386) and rt-thunk (x86-64) conversion into W
# stack calls of handler(sig, sigcontext) lives in lib/signal.w
# (signal_install_handler), shared with lib/crash.w. The *_entry
# wrappers below are the i386 side: the kernel calls them with the
# classic frame [restorer][sig][sigcontext...], so &sig + 4 is the
# sigcontext.

void wdbg_trap_entry(int sig):
	wdbg_trap(sig, &sig + 4)


void wdbg_fatal_entry(int sig):
	wdbg_fatal(sig, &sig + 4)


# Rebuild the debuggee's symbol and line tables for attach mode by compiling
# its source through the same driver path that produced the on-disk binary
# (link_impl with the ELF backend). code_offset is then the load base and the
# tables hold the target's real addresses, so attach needs no remapping. The
# ELF image goes to /dev/null; only the in-memory tables are kept.
#
# link_impl resets word_size to the x64 default unless its first argument
# is a target selector word ("x86", "x64", ...), so this always passes one
# -- otherwise every attach recompile under bin/wdbg would build 64-bit
# tables and byte-mismatch against a 32-bit /proc/<pid>/exe at
# calibration, permanently falling back to raw mode. The
# word size to compile for is the running debugger binary's own
# (__word_size__): exactly like the in-process path (which sets
# word_size = __word_size__ a few lines down in wdbg_main), attach mode
# symbolizes 64-bit targets by running as bin/wdbg64, not by asking bin/wdbg
# to cross-symbolize a 64-bit process.
#
# An x64 binary is position-independent by default and fixed-address
# under --no-pie; the recompile must agree or its image, and so the
# calibration, would not match. The target's own ELF header says which
# (e_type: 3 = ET_DYN, 2 = ET_EXEC), so no flag is needed; --pie is still
# accepted for a target whose /proc/<pid>/exe cannot be read.
void wdbg_attach_compile(char* target, int pid):
	int n = 5
	char* pie_arg = cast(char*, 0)
	if (args_has_bool_flag(c"pie")): pie_arg = c"--pie"
	char* exe_header = cast(char*, malloc(18))
	if (at_read_exe_image(pid, exe_header, 18)):
		if ((exe_header[16] == 3) && (__word_size__ == 8)): pie_arg = c"--pie"
		else if (exe_header[16] == 2): pie_arg = c"--no-pie"
	free(exe_header)
	# The AST front end is link_impl's default; only a streaming, retaining
	# or required session needs flags (two for --streaming --ast-expressions).
	if (ast_expressions_mode < 2): n = n + 1
	if (ast_expressions_mode == 1): n = n + 1
	if (ast_retain_mode): n = n + 1
	if (ast_required_mode): n = n + 1
	int with_inline = args_has_flag(c"inline")
	if (with_inline): n = n + 1
	int without_inline = args_has_flag(c"no-inline")
	if (without_inline): n = n + 1
	# and one built with --no-dce still holds the functions nothing
	# reaches, at the addresses they were emitted at
	int without_dce = args_has_flag(c"no-dce")
	if (without_dce): n = n + 1
	# Likewise a binary built with --no-crash-handler: its image has no
	# default crash report (lib/crash_default.w) and no entry thunk.
	int without_crash_handler = args_has_bool_flag(c"no-crash-handler")
	if (without_crash_handler): n = n + 1
	if (pie_arg != 0): n = n + 1
	int argv = cast(int, malloc(n * __word_size__))
	int idx = 0
	save_word(cast(char*, argv + idx * __word_size__), cast(int, c"wdbg"))
	idx = idx + 1
	char* selector = c"x86"
	if (__word_size__ == 8): selector = c"x64"
	save_word(cast(char*, argv + idx * __word_size__), cast(int, selector))
	idx = idx + 1
	# The recompile must lower exactly as the binary's compile did, so
	# the AST modes wdbg runs with are forwarded. Full-expression mode is
	# the driver's default; --ast-emit-retained implies the retained forest.
	if (ast_expressions_mode < 2):
		save_word(cast(char*, argv + idx * __word_size__), cast(int, c"--streaming"))
		idx = idx + 1
	if (ast_expressions_mode == 1):
		save_word(cast(char*, argv + idx * __word_size__), cast(int, c"--ast-expressions"))
		idx = idx + 1
	if (ast_retain_mode):
		char* ast_flag = c"--ast-retain"
		if (ast_emit_retained_mode): ast_flag = c"--ast-emit-retained"
		save_word(cast(char*, argv + idx * __word_size__), cast(int, ast_flag))
		idx = idx + 1
	if (ast_required_mode):
		save_word(cast(char*, argv + idx * __word_size__), cast(int, c"--ast-required"))
		idx = idx + 1
	# A binary built with --inline or --no-inline is recompiled the same
	# way when wdbg is given the flag too; otherwise the recompile
	# inlines the tiny leaves, as the default build did.
	if (with_inline):
		save_word(cast(char*, argv + idx * __word_size__), cast(int, c"--inline"))
		idx = idx + 1
	if (without_inline):
		save_word(cast(char*, argv + idx * __word_size__), cast(int, c"--no-inline"))
		idx = idx + 1
	if (without_dce):
		save_word(cast(char*, argv + idx * __word_size__), cast(int, c"--no-dce"))
		idx = idx + 1
	if (without_crash_handler):
		save_word(cast(char*, argv + idx * __word_size__), cast(int, c"--no-crash-handler"))
		idx = idx + 1
	if (pie_arg != 0):
		save_word(cast(char*, argv + idx * __word_size__), cast(int, pie_arg))
		idx = idx + 1
	save_word(cast(char*, argv + idx * __word_size__), cast(int, target))
	idx = idx + 1
	save_word(cast(char*, argv + idx * __word_size__), cast(int, c"-o"))
	idx = idx + 1
	save_word(cast(char*, argv + idx * __word_size__), cast(int, c"/dev/null"))
	link_impl(n, argv, 1, 0)


int wdbg_main(int argc, int argv):
	# A no-op when the compiler driver ('w --debug') already allocated
	malloc_host_freelist_mode()
	args_init(argc, argv)
	repl_ast_options()
	# Quiet the compiler driver: wdbg is entered through its own main (not
	# w.w's, which sets this), so without it the attach-mode recompile and
	# the in-process compile would print progress noise to stdout.
	verbosity = -1

	# The target is the first argument ending in .w, so the boolean
	# --break_* flags can appear on either side of it
	char* target = 0
	int i = 1
	while (i < args_count()):
		if (ends_with(args_get(i), c".w")):
			if (target == 0): target = args_get(i)
		i = i + 1

	# --attach <pid>: control a running process through ptrace instead of
	# starting one. This is a wholly separate path from the in-process model
	# below, so it returns here rather than mmapping and running a debuggee.
	# With a source, compile it exactly as the on-disk binary was built
	# (wdbg_attach_compile) so the symbol/line tables carry the target's real
	# addresses; without one, attach in raw-address mode.
	char* attach_arg = args_value(c"attach")
	if (attach_arg != 0):
		int attach_pid = atoi(attach_arg)
		if (attach_pid <= 0):
			println2(c"wdbg: --attach needs a process id")
			exit(1)
		if (target != 0):
			wdbg_attach_compile(target, attach_pid)
			exit(wdbg_attach_run(attach_pid, 1))
		exit(wdbg_attach_run(attach_pid, 0))

	if (target == 0):
		println2(c"usage: wdbg <file.w> [--break_start] [--break_end] [--streaming] [--ast-emit-retained]")
		println2(c"   or: wdbg [--inline|--no-inline] [--no-dce] [--no-crash-handler] --attach <pid> [file.w]")
		exit(1)

	# The in-process model (repl/core.w's repl_inprocess_setup): the
	# debuggee runs from the executable buffer, compiled after the
	# runtime stubs and the container runtime, and the shared eval engine
	# backs the print/eval and repl commands. wdbg keeps its own signal
	# handlers; wdbg_fatal forwards to repl_fault while an eval's fault
	# window is active.
	repl_inprocess_setup()
	# Per-thread storage as in the REPL, so a debuggee may declare
	# thread_local and run lib/thread.w and lib/safe_thread.w threads;
	# each of them can stop (dbg_thread_stops)
	repl_threads_enable()
	dbg_thread_stops = repl_threads_enabled

	# Every call stays a call (unit A5, compiler/inline_table.w), even
	# under --inline: a breakpoint on a function is reached through a
	# call of it, and a callee whose body was emitted in place of its
	# calls would never be entered. The attach-mode recompile above
	# keeps the binary's own inlining, since its tables must match it.
	inline_disabled = 1
	# Arguments stay on the stack too (unit O5's register entries): a
	# parameter that a register call delivered lives only in a caller-
	# saved register, which 'print', 'info args' and the outer frames
	# cannot read (debugger/locals.w reads r12-r15 alone)
	reg_args_disabled = 1
	int first_node = retained_node_count()
	compile_input_file(target)
	# On-demand runtimes for to_json/from_json and f"..." template
	# strings used by the debuggee, plus its queued generic
	# instantiations; then the checker, before the debuggee runs (#713)
	repl_finish_load(first_node)

	int* target_main = cast(int*, sym_address(c"main"))
	asserts(c"debuggee has no main()", target_main != 0)

	bp_init()
	dbg_memory_init()
	dbg_registers_init()
	dbg_rearm_bp = -1
	# Disassembly reads the debuggee's code directly; the compiler's own
	# symbol table (still loaded from the in-process compile) symbolizes it.
	dbg_disas_read_fn = cast(int, dbg_disas_read_local)
	dbg_disas_symbols = 1

	# SA_NODEFER (0x40000000) keeps SIGTRAP deliverable inside the
	# handler, so 'debugger' statements reached through the print/eval
	# command nest instead of killing the process. On x86 the kernel
	# calls the 1-argument entry wrappers; on x64 the thunks call the
	# 2-argument handlers directly. The fatal handlers take SA_NODEFER
	# too: a fault in an evaluated entry long-jumps out of wdbg_fatal
	# (via repl_fault) without sigreturn, and the signal must not stay
	# blocked for the next fault.
	int trap_handler = cast(int, wdbg_trap_entry)
	int fatal_handler = cast(int, wdbg_fatal_entry)
	if (__word_size__ == 8):
		trap_handler = cast(int, wdbg_trap)
		fatal_handler = cast(int, wdbg_fatal)
	signal_install_handler(5, trap_handler, 1073741824) /* SIGTRAP */
	signal_install_handler(4, fatal_handler, 1073741824) /* SIGILL */
	signal_install_handler(7, fatal_handler, 1073741824) /* SIGBUS */
	signal_install_handler(8, fatal_handler, 1073741824) /* SIGFPE */
	signal_install_handler(11, fatal_handler, 1073741824) /* SIGSEGV */

	if (term_isatty(0)): line_edit_history_load(c"~/.wdbg_history")

	println(c"wdbg: 'debugger' statements trap into the command loop (type 'help' for commands)")

	if (args_has_flag(c"break_start")): debugger
	else if (saw_debugger_statement == 0):
		# Nothing will pause the debuggee before it runs: no 'debugger'
		# statement anywhere in the compiled program, and --break_start
		# wasn't passed. Any breakpoint/condition/log commands already
		# queued on stdin have not been read yet (the command loop only
		# starts on a trap) and will not apply -- the debuggee just runs
		# to completion or a crash. Warn instead of silently dropping them.
		println2(c"wdbg: no --break_start and no 'debugger' statement in the program; it will run unmanaged until a trap or crash, so breakpoints queued on stdin before then will not apply")

	int result = target_main(argc, argv)
	# Wait for a stop on another debuggee thread to end
	if (dbg_thread_stops): repl_host_enter()

	if (args_has_flag(c"break_end")): debugger

	print(c"wdbg: debuggee main returned ")
	char* digits = itoa(result)
	println(digits)
	free(digits)
	repl_cleanup()
	return 0
