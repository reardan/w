# wbuild: binary=wsafefuzz
# wbuild: target=wsafefuzz_smoke tag=tests dep=wsafefuzz dep=wgrind
# wbuild: step="rm -rf bin/wsafefuzz_smoke bin/wsafefuzz_smoke_one bin/wsafefuzz_smoke_three"
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke --seed 7 --cases 240 --jobs 4 --min-accept 50 --fail-on-findings" expect_stdout="programs generated: 240" expect_stdout="findings: 0" timeout=600000
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke_one --seed 7 --cases 60 --jobs 1 --no-memcheck" expect_stdout="programs generated: 60" timeout=600000
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke_three --seed 7 --cases 60 --jobs 3 --no-memcheck" expect_stdout="programs generated: 60" timeout=600000
# wbuild: step="bin/wsafefuzz --compare bin/wsafefuzz_smoke_one/summary.txt bin/wsafefuzz_smoke_three/summary.txt" expect_stdout="wsafefuzz: same programs, same verdicts"
# wbuild: step="bin/wsafefuzz --compare bin/wsafefuzz_smoke/summary.txt bin/wsafefuzz_smoke_one/summary.txt" expect_status=1 expect_stdout="wsafefuzz: the two runs differ"
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke --check tests/safe_fuzz/dangling_view_fixture.w" expect_status=3 expect_stdout="not accepted by --safe"
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke --check tests/safe_fuzz/clean_fixture.w" expect_status=3 expect_stdout="accepted, no finding"
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke --check tests/safe_fuzz/trap_fixture.w" expect_status=3 expect_stdout="accepted, no finding (checked trap: buffer index out of range: index 5, length 1)"
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke --unchecked --check tests/safe_fuzz/dangling_view_fixture.w" expect_stdout="finding: crash (status 139 SIGSEGV)"
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke --unchecked --expect 'leak at exit' --check tests/safe_fuzz/leak_fixture.w" expect_stdout="finding: leak at exit"
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke --unchecked --no-memcheck --check tests/safe_fuzz/leak_fixture.w" expect_status=3 expect_stdout="accepted, no finding"
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke --unchecked --minimize tests/safe_fuzz/dangling_view_fixture.w" expect_stdout="minimized: "
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_smoke --unchecked --check bin/wsafefuzz_smoke/dangling_view_fixture.w.min.w" expect_stdout="finding: crash (status 139 SIGSEGV)"
# wbuild: step="bin/wsafefuzz --cases 1" expect_status=2 expect_stderr="wsafefuzz: --out is required"
# wbuild: target=wsafefuzz_campaign dep=wsafefuzz dep=wgrind
# wbuild: step="bin/wsafefuzz --out bin/wsafefuzz_campaign --jobs 4 --min-accept 50 --fail-on-findings" timeout=7200000
/*
wsafefuzz: soundness fuzzer for the ownership checker (issue #934, unit
A5 of docs/projects/rust_gap_plan.md; docs/projects/safe_mode.md,
"Soundness fuzzing").

The checker's own tests show that it rejects programs with ownership
and borrowing errors. This tool tests the converse: a program that
'--safe' accepts and that contains no 'unsafe:' block must never
perform an invalid memory access. It generates small programs in the
checked subset (tools/fuzz/safe_gen.w), compiles them with '--safe',
discards the rejected ones, and runs every accepted one three times:

  1. plainly, on the free-list allocator;
  2. with W_DEBUG_ALLOC=1, the guard-page allocator (a use after free
     or an overrun faults, a double or invalid free is diagnosed);
  3. under 'bin/wgrind' (Valgrind Memcheck: invalid reads and writes,
     use after free, uninitialised reads, and every block still
     allocated at exit).

An accepted program may end in exactly two ways: its entry returns 0,
or a checked trap (an index out of range, a pop from an empty buffer, a
missing map key: exit status 1 and a message from the runtime's trap
functions). Anything else is a finding:

  crash                 a signal, in any run
  allocator diagnostic  'memory_debug:' output (double free, invalid
                        free, a canary overwritten)
  invalid access        a Memcheck 'Invalid read/write/free' or an
                        uninitialised read
  leak at exit          blocks still allocated after a return of 0 (a
                        trap ends the process without cleanup, so a
                        trapped run is not checked for leaks)
  divergence            the three runs do not print the same lines and
                        end the same way: the program's behaviour
                        depends on the allocator
  unexpected status     any other exit status
  hang                  a run that exceeds --timeout-ms
  compiler crash        the compiler died instead of accepting or
                        rejecting

Each finding is saved as <out>/findings/<sha256>.w with a .log next to
it (seed, case, compile command, the runs). Findings are triaged by
hand: a checker bug (the program is invalid and was accepted), an
audited-runtime bug (lib/safe_*.w), a code generation bug, or a
generator bug (the program reached something other than a checked
trap by design).

Programs are compiled in batches (--batch, default 8), because a
compile costs far more than a run and almost all of that cost is the
runtime every program shares. A batch is one source file: the prelude,
each program's functions under its own name prefix, and a main that
runs the programs its argument count selects (no arguments: all; n
arguments: the programs whose bit is set in n). When the compiler
rejects the batch, the error locations name the programs at fault;
they are counted as rejected and the rest is compiled again. Each
accepted program then runs on its own in runs 1 and 2. Run 3 takes all
the programs that returned 0 in one Memcheck process, and falls back
to one process per program when that reports anything; a program that
trapped gets its own. A finding is confirmed by compiling that program
alone, and the standalone program is what is saved; one that only
shows inside its batch is saved as the whole batch.

Usage:
  wsafefuzz --out <dir> [--seed N] [--cases N] [--seconds N] [--jobs N]
            [--batch N] [--compiler <exe>] [--wgrind <exe>]
            [--no-memcheck] [--timeout-ms N] [--min-accept P]
            [--fail-on-findings]
  wsafefuzz --print <case> [--seed N]
  wsafefuzz --out <dir> [--unchecked] [--variant N] [--expect <kind>]
            --check <file>
  wsafefuzz --out <dir> [--unchecked] [--variant N] --minimize <file>
  wsafefuzz --compare <summary> <summary>

Case i draws from tools/fuzz/core.w's wf_rng(seed, i), and a batch's
compile flags are a function of its number (plain, '--no-regs
--no-inline', '--inline', or the 32-bit 'x86' target), so a run with
--cases is reproducible whatever --jobs is, and '--print <case> --seed
N' prints any program again. Without --seed the seed is $WFUZZ_SEED,
else 1: the nightly campaign passes its run number, so every night
fuzzes new programs and the summary's 'seed:' line says which. The run
stops after --cases cases or --seconds seconds; with neither,
$WFUZZ_SECONDS seconds (default 300), like wfuzz. --jobs N runs N worker processes, each taking the batches
whose number is its index modulo N.

The summary (stdout and <out>/summary.txt) reports the programs
generated, accepted and rejected, how the accepted ones ended, the
findings by kind, the most frequent rejection messages, and for every
construct the generator knows how many generated and how many accepted
programs used it. A generator whose programs are mostly rejected tests
nothing: --min-accept P makes the run fail (exit status 1) when fewer
than P percent were accepted. --fail-on-findings does the same for any
finding. Without Valgrind the Memcheck run is skipped and the summary
says so; --no-memcheck skips it on purpose.

--check <file> runs one given program through the same three runs and
exits 0 when it is a finding (of kind --expect, when given), 3
otherwise. --unchecked compiles it without '--safe': that is how the
tool's own test shows the oracle catches a dangling view and a leak the
checker would never accept. --variant N compiles with the flags of a
batch (0 plain, 1 '--no-regs --no-inline', 2 '--inline', 3 the 'x86'
target); a finding's log shows which its batch used. --minimize <file> shrinks a finding with
'bin/wv2 reduce', using '--check --expect <its kind>' as the predicate,
and writes <out>/<name>.min.w.
*/
import lib.lib
import lib.args
import lib.env
import lib.file
import lib.path
import lib.process
import lib.str
import structures.string
import tools.fuzz.core
import tools.fuzz.safe_gen


struct wsf_run:
	int status
	char* stdout_text
	char* stderr_text


struct wsf_state:
	char* out
	char* work
	char* case_path
	char* binary_path
	char* compiler
	char* wgrind
	int memcheck        # 1 when the Memcheck run is on
	int unchecked       # compile without --safe (--check only)
	int timeout_ms
	int seed
	int batch           # programs per compile
	int variant         # compile flags of --check and --minimize
	int compiles        # compiler runs
	int generated
	int accepted
	int rejected
	int risky_generated
	int risky_accepted
	int clean
	int trapped
	int findings
	int memcheck_runs
	list[char*] finding_kinds
	list[int] finding_counts
	list[char*] finding_first
	list[char*] reject_messages
	list[int] reject_counts
	list[int] feature_generated
	list[int] feature_accepted
	string_builder* verdicts   # one line per case, for --compare


void wsf_fail(char* detail):
	print2(c"wsafefuzz: ")
	println2(detail)
	exit(2)


void wsf_mkdir(char* path):
	mkdir(path, 493)
	if (path_exists(path) == 0): wsf_fail(f"cannot create {path}")


wsf_state* wsf_state_new(char* out):
	wsf_state* st = new wsf_state()
	st.out = out
	st.work = 0
	st.compiler = c"bin/wv2"
	st.wgrind = c"bin/wgrind"
	st.memcheck = 1
	st.unchecked = 0
	st.timeout_ms = 20000
	st.seed = 1
	st.batch = 8
	st.variant = 0
	st.compiles = 0
	st.generated = 0
	st.accepted = 0
	st.rejected = 0
	st.risky_generated = 0
	st.risky_accepted = 0
	st.clean = 0
	st.trapped = 0
	st.findings = 0
	st.memcheck_runs = 0
	st.finding_kinds = new list[char*]
	st.finding_counts = new list[int]
	st.finding_first = new list[char*]
	st.reject_messages = new list[char*]
	st.reject_counts = new list[int]
	st.feature_generated = new list[int]
	st.feature_accepted = new list[int]
	for i in range(sg_feature_count()):
		st.feature_generated.push(0)
		st.feature_accepted.push(0)
	st.verdicts = string_new()
	return st


void wsf_use_work(wsf_state* st, char* work):
	st.work = work
	wsf_mkdir(st.out)
	wsf_mkdir(f"{st.out}/work")
	wsf_mkdir(work)
	wsf_mkdir(f"{st.out}/findings")
	st.case_path = f"{work}/case.w"
	st.binary_path = f"{work}/case.bin"


wsf_run* wsf_exec(wsf_state* st, list[char*] argv, char** env):
	char** v = strv_new(argv.length + 1)
	for i in range(argv.length): strv_set(v, i, argv[i])
	spawn_options* opts = spawn_options_new()
	opts.env = env
	opts.new_group = 1
	process_result* r = process_run(argv[0], v, opts, 0, st.timeout_ms)
	free(opts)
	free(cast(void*, v))
	if (r == 0): wsf_fail(f"cannot run {argv[0]}")
	wsf_run* run = new wsf_run()
	run.status = r.status
	run.stdout_text = r.stdout_text
	run.stderr_text = r.stderr_text
	free(r)
	return run


void wsf_run_free(wsf_run* run):
	free(run.stdout_text)
	free(run.stderr_text)
	free(run)


# The compile flags of a batch: a function of its number, so every
# variant is covered and a case can be rebuilt from seed and number.
list[char*] wsf_compile_command(wsf_state* st, int variant):
	list[char*] argv = new list[char*]
	argv.push(st.compiler)
	if (variant == 3): argv.push(c"x86")
	if (st.unchecked == 0): argv.push(c"--safe")
	if (variant == 1):
		argv.push(c"--no-regs")
		argv.push(c"--no-inline")
	if (variant == 2): argv.push(c"--inline")
	argv.push(st.case_path)
	argv.push(c"-o")
	argv.push(st.binary_path)
	return argv


char* wsf_join(list[char*] words):
	string_builder* b = string_new()
	for i in range(words.length):
		if (i > 0): string_append_char(b, ' ')
		string_append(b, words[i])
	char* text = b.data
	free(b)
	return text


int wsf_contains(char* text, char* needle):
	return index_of(text, needle) >= 0


char* wsf_first_line(char* text):
	int n = 0
	while ((text[n] != 0) && (text[n] != 10)): n = n + 1
	char* line = strclone(text)
	line[n] = 0
	return line


# The first 'error:' line of a rejection, with quoted names and numbers
# blanked so that the same rule counts once.
char* wsf_reject_message(char* stderr_text):
	int at = index_of(stderr_text, c"error: ")
	if (at < 0): return c"(no error line)"
	char* line = wsf_first_line(stderr_text + at + 7)
	string_builder* b = string_new()
	int i = 0
	while (line[i] != 0):
		if (line[i] == 39):
			string_append(b, c"'_'")
			i = i + 1
			while ((line[i] != 0) && (line[i] != 39)): i = i + 1
			if (line[i] == 39): i = i + 1
		else if ((line[i] >= '0') && (line[i] <= '9')):
			string_append_char(b, 'N')
			while ((line[i] >= '0') && (line[i] <= '9')): i = i + 1
		else:
			string_append_char(b, line[i])
			i = i + 1
	char* text = b.data
	free(b)
	free(line)
	return text


void wsf_count(list[char*] names, list[int] counts, char* name, int by):
	for i in range(names.length):
		if (strcmp(names[i], name) == 0):
			counts[i] = counts[i] + by
			return
	names.push(strclone(name))
	counts.push(by)


# A checked trap: exit status 1, and the stack trace under the message
# starts in one of the runtime's trap functions ('__w_trap',
# '__w_list_index_trap', '__w_map_missing_key', ...).
int wsf_is_trap(wsf_run* run):
	if (run.status != 1): return 0
	if (wsf_contains(run.stderr_text, c"memory_debug:")): return 0
	int at = index_of(run.stderr_text, c"stack trace (most recent call first):\n")
	if (at < 0): return 0
	return starts_with(run.stderr_text + at + 38, c"  at __w_")


char* wsf_signal_name(int status):
	if (status == 132): return c" SIGILL"
	if (status == 134): return c" SIGABRT"
	if (status == 135): return c" SIGBUS"
	if (status == 136): return c" SIGFPE"
	if (status == 139): return c" SIGSEGV"
	return c""


# How one run ended: 0 for a return of 0 from main, 1 for a checked
# trap, otherwise a finding kind.
char* wsf_run_kind(wsf_run* run, int* ending):
	*ending = 2
	if (run.status == process_status_timeout): return c"hang"
	if (wsf_contains(run.stderr_text, c"memory_debug:")): return c"allocator diagnostic"
	if (run.status >= 129): return f"crash (status {run.status}{wsf_signal_name(run.status)})"
	if (run.status == 0):
		*ending = 0
		return 0
	if (wsf_is_trap(run)):
		*ending = 1
		return 0
	return f"unexpected status {run.status}"


int wsf_number_after(char* text, char* marker):
	int at = index_of(text, marker)
	if (at < 0): return -1
	int i = at + strlen(marker)
	int value = 0
	while (((text[i] >= '0') && (text[i] <= '9')) || (text[i] == ',')):
		if (text[i] != ','): value = value * 10 + (text[i] - '0')
		i = i + 1
	return value


# What Memcheck reported, or 0. A trapped run is not checked for leaks:
# a trap ends the process without cleanup.
char* wsf_memcheck_kind(char* report, int trapped):
	if (wsf_contains(report, c"Invalid read")): return c"invalid access (Memcheck: invalid read)"
	if (wsf_contains(report, c"Invalid write")): return c"invalid access (Memcheck: invalid write)"
	if (wsf_contains(report, c"Invalid free")): return c"invalid access (Memcheck: invalid free)"
	if (wsf_contains(report, c"uninitialised")): return c"invalid access (Memcheck: uninitialised read)"
	if (trapped): return 0
	int at = index_of(report, c"in use at exit: ")
	if (at < 0): return c"unexpected status (no Memcheck heap summary)"
	if (wsf_number_after(report + at, c" bytes in ") > 0): return c"leak at exit"
	return 0


# Memcheck writes its report to stderr, around the program's own lines.
# The program's lines are the ones that do not start with '=='.
char* wsf_program_stderr(char* text):
	string_builder* b = string_new()
	int i = 0
	while (text[i] != 0):
		int end = i
		while ((text[end] != 0) && (text[end] != 10)): end = end + 1
		if ((text[i] != '=') || (text[i + 1] != '=')):
			for j in range(i, end): string_append_char(b, text[j])
			string_append_char(b, 10)
		i = end
		if (text[i] == 10): i = i + 1
	char* result = b.data
	free(b)
	return result


void wsf_log_run(string_builder* log, char* title, wsf_run* run):
	string_append(log, f"--- {title}: status {run.status}{wsf_signal_name(run.status)}\n")
	string_append(log, c"stdout:\n")
	string_append(log, run.stdout_text)
	string_append(log, c"stderr:\n")
	string_append(log, run.stderr_text)


# The command that runs the programs 'mask' selects from the compiled
# batch: one dummy argument per unit of the mask (0 runs them all).
list[char*] wsf_run_command(wsf_state* st, int mask):
	list[char*] argv = new list[char*]
	argv.push(st.binary_path)
	for i in range(mask): argv.push(c"x")
	return argv


# What the Memcheck run of 'mask' shows, or 0. expected is what the
# plain run printed; trap is the plain run's trap line, or 0 when it
# returned 0.
char* wsf_memcheck(wsf_state* st, string_builder* log, int mask, char* expected, char* trap):
	list[char*] argv = wsf_run_command(st, mask)
	argv.insert(0, st.wgrind)
	wsf_run* checked = wsf_exec(st, argv, 0)
	wsf_log_run(log, c"bin/wgrind run", checked)
	st.memcheck_runs = st.memcheck_runs + 1
	char* kind = 0
	if (checked.status == process_status_timeout): kind = c"hang"
	else:
		kind = wsf_memcheck_kind(checked.stderr_text, trap != 0)
		if ((kind == 0) && (strcmp(checked.stdout_text, expected) != 0)):
			kind = c"divergence (free list and Memcheck runs differ)"
		if ((kind == 0) && (trap != 0)):
			char* own_lines = wsf_program_stderr(checked.stderr_text)
			if (strcmp(wsf_first_line(own_lines), trap) != 0): kind = c"divergence (free list and Memcheck runs trap differently)"
	wsf_run_free(checked)
	return kind


# Runs 1 and 2 of the programs 'mask' selects. Returns the finding
# kind, or 0 with *ending 0 (returned 0) or 1 (checked trap), *note the
# trap line and *printed what the plain run wrote to stdout.
char* wsf_native_runs(wsf_state* st, string_builder* log, int mask, int* ending, char** note, char** printed):
	list[char*] argv = wsf_run_command(st, mask)
	*note = c""
	wsf_run* plain = wsf_exec(st, argv, 0)
	wsf_log_run(log, c"plain run", plain)
	int plain_ending = 0
	char* kind = wsf_run_kind(plain, &plain_ending)
	*ending = plain_ending
	*printed = strclone(plain.stdout_text)
	if (plain_ending == 1): *note = wsf_first_line(plain.stderr_text)
	wsf_run* guarded = wsf_exec(st, argv, env_copy_with(env_current(), c"W_DEBUG_ALLOC", c"1"))
	wsf_log_run(log, c"W_DEBUG_ALLOC=1 run", guarded)
	int guarded_ending = 0
	char* guarded_kind = wsf_run_kind(guarded, &guarded_ending)
	if (kind == 0): kind = guarded_kind
	if ((kind == 0) && ((guarded_ending != plain_ending) || (strcmp(guarded.stdout_text, plain.stdout_text) != 0))):
		kind = c"divergence (free list and debug allocator runs differ)"
	if ((kind == 0) && (plain_ending == 1)):
		char* guarded_trap = wsf_first_line(guarded.stderr_text)
		if (strcmp(guarded_trap, *note) != 0): kind = c"divergence (free list and debug allocator runs trap differently)"
	wsf_run_free(plain)
	wsf_run_free(guarded)
	return kind


# All three runs of a compiled standalone program.
char* wsf_oracle(wsf_state* st, string_builder* log, int* ending, char** note):
	char* printed = 0
	char* kind = wsf_native_runs(st, log, 0, ending, note, &printed)
	if (st.memcheck && (kind == 0)):
		char* trap = 0
		if (*ending == 1): trap = *note
		kind = wsf_memcheck(st, log, 0, printed, trap)
	return kind


void wsf_save_finding(wsf_state* st, char* kind, char* text, char* log):
	char* hash = wf_hash(text, strlen(text))
	char* base = f"{st.out}/findings/{hash}"
	wf_write(f"{base}.w", text)
	wf_write(f"{base}.log", log)
	st.findings = st.findings + 1
	int known = 0
	for i in range(st.finding_kinds.length):
		if (strcmp(st.finding_kinds[i], kind) == 0):
			st.finding_counts[i] = st.finding_counts[i] + 1
			known = 1
	if (known == 0):
		st.finding_kinds.push(strclone(kind))
		st.finding_counts.push(1)
		st.finding_first.push(f"findings/{hash}.w")


# Compiles the text at st.case_path. Returns 0 when the compiler
# accepted it, 1 when it rejected it (*errors holds its stderr), or a
# finding kind when it did neither.
char* wsf_compile(wsf_state* st, int variant, string_builder* log, int* accepted, char** errors):
	unlink(st.binary_path)
	list[char*] command = wsf_compile_command(st, variant)
	string_append(log, f"compile: {wsf_join(command)}\n")
	wsf_run* compile = wsf_exec(st, command, 0)
	st.compiles = st.compiles + 1
	*accepted = 0
	*errors = c""
	char* kind = 0
	if (compile.status == process_status_timeout): kind = c"compiler hang"
	else if (compile.status == 1): *errors = strclone(compile.stderr_text)
	else if ((compile.status != 0) || (path_exists(st.binary_path) == 0)):
		kind = f"compiler crash (status {compile.status}{wsf_signal_name(compile.status)})"
	else: *accepted = 1
	if (kind != 0): wsf_log_run(log, c"compiler", compile)
	wsf_run_free(compile)
	return kind


# One standalone program through the whole pipeline. Returns the
# finding kind, or 0; *accepted says whether the compiler took it.
char* wsf_program(wsf_state* st, int variant, char* text, int* accepted, string_builder* log, int* ending, char** note):
	wf_write(st.case_path, text)
	*ending = 2
	*note = c""
	char* errors = c""
	char* kind = wsf_compile(st, variant, log, accepted, &errors)
	if (kind != 0): return kind
	if (*accepted == 0):
		*note = wsf_reject_message(errors)
		return 0
	return wsf_oracle(st, log, ending, note)


# A batch member's state while its batch is compiled and run.
struct wsf_member:
	int case_id
	sg_program* program
	int first_line   # of its functions in the batch source
	int slot         # its bit number in the batch main, once accepted
	int verdict      # 0 pending, 1 rejected, 2 clean, 3 trap, 4 finding
	char* note       # rejection message or trap line
	char* printed    # stdout of its plain run


void wsf_record(wsf_state* st, wsf_member* m):
	sg_program* program = m.program
	# An accepted program that drew against the model is worth reading:
	# the summary's verdict list says which ones did.
	char* against = c""
	if (program.hazards > 0): against = c" (drew against the model)"
	if (m.verdict != 1):
		st.accepted = st.accepted + 1
		if (program.hazards > 0): st.risky_accepted = st.risky_accepted + 1
		for i in range(sg_feature_count()):
			if (program.features[i]): st.feature_accepted[i] = st.feature_accepted[i] + 1
	if (m.verdict == 1):
		st.rejected = st.rejected + 1
		wsf_count(st.reject_messages, st.reject_counts, m.note, 1)
		string_append(st.verdicts, f"{m.case_id} rejected\n")
	else if (m.verdict == 2):
		st.clean = st.clean + 1
		string_append(st.verdicts, f"{m.case_id} clean{against}\n")
	else if (m.verdict == 3):
		st.trapped = st.trapped + 1
		string_append(st.verdicts, f"{m.case_id} trap{against}\n")
	else: string_append(st.verdicts, f"{m.case_id} finding{against}\n")


# A program compiled and run on its own: the path for a batch the
# compiler neither accepted nor rejected with a location, and the
# confirmation of every finding. Returns the finding kind, or 0.
char* wsf_alone(wsf_state* st, wsf_member* m, int variant, string_builder* log):
	char* text = sg_standalone(m.program)
	string_append(log, f"seed {st.seed}\ncase {m.case_id} (standalone)\n")
	int accepted = 0
	int ending = 0
	char* note = c""
	char* kind = wsf_program(st, variant, text, &accepted, log, &ending, &note)
	if (kind != 0): return kind
	m.note = note
	if (accepted == 0): m.verdict = 1
	else if (ending == 1): m.verdict = 3
	else: m.verdict = 2
	return 0


void wsf_finding(wsf_state* st, wsf_member* m, char* kind, char* text, char* log):
	m.verdict = 4
	wsf_save_finding(st, kind, text, log)
	println2(f"wsafefuzz: case {m.case_id}: {kind}")


void wsf_alone_all(wsf_state* st, list[wsf_member*] members, int variant):
	for wsf_member* m in members:
		if (m.verdict != 0): continue
		string_builder* log = string_new()
		char* kind = wsf_alone(st, m, variant, log)
		if (kind != 0):
			string_append(log, f"finding: {kind}\n")
			wsf_finding(st, m, kind, sg_standalone(m.program), log.data)
		string_free(log)


# The batch source for the pending members: prelude, their functions,
# and a main that runs the programs whose bit is set in its argument
# count minus one (none set: all).
char* wsf_batch_text(list[wsf_member*] members):
	string_builder* b = string_new()
	char* prelude = sg_prelude()
	string_append(b, prelude)
	int line = 1
	for i in range(strlen(prelude)):
		if (prelude[i] == 10): line = line + 1
	int slot = 0
	for wsf_member* m in members:
		if (m.verdict != 0): continue
		m.first_line = line
		m.slot = slot
		slot = slot + 1
		string_append(b, m.program.part)
		line = line + m.program.lines
	string_append(b, c"int fz_selected(int mask, int bit):\n\tif mask == 0: return 1\n\treturn (mask & bit) != 0\n\n\nint main(int argc, int argv):\n\tint mask = argc - 1\n\tint status = 0\n")
	int bit = 1
	for wsf_member* m in members:
		if (m.verdict != 0): continue
		string_append(b, f"\tif fz_selected(mask, {bit}): status = status + {m.program.entry}()\n")
		bit = bit * 2
	string_append(b, c"\treturn status\n")
	char* text = b.data
	free(b)
	return text


# Marks the members that the compiler's errors point into as rejected.
# Returns how many it marked.
int wsf_mark_rejected(list[wsf_member*] members, char* errors):
	int marked = 0
	char* message = c"(no error line)"
	int i = 0
	while (errors[i] != 0):
		int end = i
		while ((errors[end] != 0) && (errors[end] != 10)): end = end + 1
		char* line = strclone(errors + i)
		line[end - i] = 0
		if (starts_with(line, c"error: ")): message = wsf_reject_message(line)
		int arrow = index_of(line, c"--> ")
		if (arrow >= 0):
			# '--> <path>:<line>:<column>'
			int colons = 0
			int at = strlen(line)
			while ((at > arrow) && (colons < 2)):
				at = at - 1
				if (line[at] == ':'): colons = colons + 1
			int number = atoi(line + at + 1)
			for wsf_member* m in members:
				if ((m.verdict == 0) && (number >= m.first_line) && (number < m.first_line + m.program.lines)):
					m.verdict = 1
					m.note = message
					marked = marked + 1
		free(line)
		i = end
		if (errors[i] == 10): i = i + 1
	return marked


void wsf_batch(wsf_state* st, int batch, int first_case, int count):
	list[wsf_member*] members = new list[wsf_member*]
	for i in range(count):
		wsf_member* m = new wsf_member()
		m.case_id = first_case + i
		m.program = sg_generate(st.seed, m.case_id)
		m.first_line = 0
		m.slot = 0
		m.verdict = 0
		m.note = c""
		m.printed = c""
		members.push(m)
		st.generated = st.generated + 1
		if (m.program.hazards > 0): st.risky_generated = st.risky_generated + 1
		for f in range(sg_feature_count()):
			if (m.program.features[f]): st.feature_generated[f] = st.feature_generated[f] + 1
	int variant = batch % 4
	string_builder* log = string_new()
	string_append(log, f"seed {st.seed}\nbatch {batch} (cases {first_case} to {first_case + count - 1})\n")
	char* text = 0
	int compiled = 0
	int pending = count
	while ((pending > 0) && (compiled == 0)):
		text = wsf_batch_text(members)
		wf_write(st.case_path, text)
		char* errors = c""
		char* kind = wsf_compile(st, variant, log, &compiled, &errors)
		if (compiled): break
		int marked = 0
		if (kind == 0): marked = wsf_mark_rejected(members, errors)
		if (marked == 0):
			# No program to blame: decide each one on its own.
			wsf_alone_all(st, members, variant)
			pending = 0
		else: pending = pending - marked
	if (compiled):
		int clean_mask = 0
		string_builder* clean_printed = string_new()
		for wsf_member* m in members:
			if (m.verdict != 0): continue
			int bit = 1
			for s in range(m.slot): bit = bit * 2
			string_builder* own_log = string_new()
			string_append(own_log, log.data)
			string_append(own_log, f"case {m.case_id}: batch slot {m.slot}\n")
			int ending = 0
			char* note = c""
			char* printed = c""
			char* kind = wsf_native_runs(st, own_log, bit, &ending, &note, &printed)
			if ((kind == 0) && (ending == 1) && st.memcheck): kind = wsf_memcheck(st, own_log, bit, printed, note)
			m.note = note
			m.printed = printed
			if (kind == 0):
				if (ending == 1): m.verdict = 3
				else:
					m.verdict = 2
					clean_mask = clean_mask + bit
					string_append(clean_printed, printed)
			else:
				m.verdict = 5
				m.note = kind
				m.printed = own_log.data
		# One Memcheck process for every program that returned 0, then
		# one each when that process reports anything.
		if (st.memcheck && (clean_mask != 0)):
			string_builder* group_log = string_new()
			char* group_kind = wsf_memcheck(st, group_log, clean_mask, clean_printed.data, 0)
			if (group_kind != 0):
				for wsf_member* m in members:
					if (m.verdict != 2): continue
					int bit = 1
					for s in range(m.slot): bit = bit * 2
					string_builder* own_log = string_new()
					string_append(own_log, log.data)
					string_append(own_log, f"case {m.case_id}: batch slot {m.slot}\n")
					char* kind = wsf_memcheck(st, own_log, bit, m.printed, 0)
					if (kind != 0):
						m.verdict = 5
						m.note = kind
						m.printed = own_log.data
				int blamed = 0
				for wsf_member* m in members:
					if (m.verdict == 5): blamed = 1
				if (blamed == 0):
					# Only the programs together show it: the batch is the finding.
					string_append(group_log, f"finding: {group_kind} (only when the batch's programs run in one process)\n")
					wsf_save_finding(st, group_kind, text, f"{log.data}{group_log.data}")
					println2(f"wsafefuzz: batch {batch}: {group_kind}")
		# Confirm each suspect alone; the standalone program is the
		# reproduction when it shows the finding too.
		for wsf_member* m in members:
			if (m.verdict != 5): continue
			char* batch_kind = m.note
			char* batch_log = m.printed
			string_builder* alone_log = string_new()
			m.verdict = 0
			char* alone_kind = wsf_alone(st, m, variant, alone_log)
			if (alone_kind != 0):
				string_append(alone_log, f"finding: {alone_kind}\n")
				wsf_finding(st, m, alone_kind, sg_standalone(m.program), alone_log.data)
			else:
				wf_write(st.case_path, text)
				wsf_finding(st, m, batch_kind, text, f"{batch_log}finding: {batch_kind} (case {m.case_id}; not reproduced by the program alone)\n")
	for wsf_member* m in members: wsf_record(st, m)
	string_free(log)


# Worker statistics travel to the parent as one text file: 'key value'
# counters, then tab-separated records.
void wsf_write_stats(wsf_state* st, char* path):
	string_builder* b = string_new()
	string_append(b, f"generated {st.generated}\naccepted {st.accepted}\nrejected {st.rejected}\n")
	string_append(b, f"risky_generated {st.risky_generated}\nrisky_accepted {st.risky_accepted}\n")
	string_append(b, f"clean {st.clean}\ntrapped {st.trapped}\nfindings {st.findings}\nmemcheck_runs {st.memcheck_runs}\ncompiles {st.compiles}\n")
	for i in range(sg_feature_count()): string_append(b, f"feature\t{i}\t{st.feature_generated[i]}\t{st.feature_accepted[i]}\n")
	for i in range(st.reject_messages.length): string_append(b, f"reject\t{st.reject_counts[i]}\t{st.reject_messages[i]}\n")
	for i in range(st.finding_kinds.length): string_append(b, f"finding\t{st.finding_counts[i]}\t{st.finding_first[i]}\t{st.finding_kinds[i]}\n")
	string_append(b, c"verdicts\n")
	string_append(b, st.verdicts.data)
	wf_write(path, b.data)
	string_free(b)


# The text after the n-th tab of a record line.
char* wsf_field(char* line, int n):
	int i = 0
	while (n > 0):
		while ((line[i] != 0) && (line[i] != 9)): i = i + 1
		if (line[i] == 9): i = i + 1
		n = n - 1
	return line + i


void wsf_merge_stats(wsf_state* st, char* path):
	list[char*] lines = file_read_lines(path)
	if (lines == 0): wsf_fail(f"a worker left no statistics at {path} (it crashed or was killed)")
	int in_verdicts = 0
	for char* line in lines:
		if (in_verdicts):
			string_append(st.verdicts, line)
			string_append_char(st.verdicts, 10)
		else if (strcmp(line, c"verdicts") == 0): in_verdicts = 1
		else if (starts_with(line, c"generated ")): st.generated = st.generated + atoi(line + 10)
		else if (starts_with(line, c"accepted ")): st.accepted = st.accepted + atoi(line + 9)
		else if (starts_with(line, c"rejected ")): st.rejected = st.rejected + atoi(line + 9)
		else if (starts_with(line, c"risky_generated ")): st.risky_generated = st.risky_generated + atoi(line + 16)
		else if (starts_with(line, c"risky_accepted ")): st.risky_accepted = st.risky_accepted + atoi(line + 15)
		else if (starts_with(line, c"clean ")): st.clean = st.clean + atoi(line + 6)
		else if (starts_with(line, c"trapped ")): st.trapped = st.trapped + atoi(line + 8)
		else if (starts_with(line, c"findings ")): st.findings = st.findings + atoi(line + 9)
		else if (starts_with(line, c"memcheck_runs ")): st.memcheck_runs = st.memcheck_runs + atoi(line + 14)
		else if (starts_with(line, c"compiles ")): st.compiles = st.compiles + atoi(line + 9)
		else if (starts_with(line, c"feature\t")):
			int index = atoi(wsf_field(line, 1))
			st.feature_generated[index] = st.feature_generated[index] + atoi(wsf_field(line, 2))
			st.feature_accepted[index] = st.feature_accepted[index] + atoi(wsf_field(line, 3))
		else if (starts_with(line, c"reject\t")): wsf_count(st.reject_messages, st.reject_counts, wsf_field(line, 2), atoi(wsf_field(line, 1)))
		else if (starts_with(line, c"finding\t")):
			char* kind = wsf_field(line, 3)
			int known = 0
			for i in range(st.finding_kinds.length):
				if (strcmp(st.finding_kinds[i], kind) == 0):
					st.finding_counts[i] = st.finding_counts[i] + atoi(wsf_field(line, 1))
					known = 1
			if (known == 0):
				st.finding_kinds.push(strclone(kind))
				st.finding_counts.push(atoi(wsf_field(line, 1)))
				char* first = strclone(wsf_field(line, 2))
				int tab = 0
				while ((first[tab] != 0) && (first[tab] != 9)): tab = tab + 1
				first[tab] = 0
				st.finding_first.push(first)


int wsf_percent(int part, int whole):
	if (whole == 0): return 0
	return part * 100 / whole


# Verdict lines sorted by case number, so the summary does not depend
# on how the cases were split between workers.
char* wsf_sorted_verdicts(char* text):
	list[char*] lines = new list[char*]
	int i = 0
	while (text[i] != 0):
		int end = i
		while ((text[end] != 0) && (text[end] != 10)): end = end + 1
		char* line = strclone(text + i)
		line[end - i] = 0
		lines.push(line)
		i = end
		if (text[i] == 10): i = i + 1
	for a in range(1, lines.length):
		int b = a
		while ((b > 0) && (atoi(lines[b - 1]) > atoi(lines[b]))):
			char* swap = lines[b]
			lines[b] = lines[b - 1]
			lines[b - 1] = swap
			b = b - 1
	string_builder* sorted = string_new()
	for char* line in lines:
		string_append(sorted, line)
		string_append_char(sorted, 10)
	char* result = sorted.data
	free(sorted)
	return result


void wsf_summary(wsf_state* st, int elapsed_ms, int jobs):
	string_builder* b = string_new()
	string_append(b, f"compiler: {st.compiler} --safe\n")
	string_append(b, f"seed: {st.seed}\n")
	string_append(b, f"programs generated: {st.generated}\n")
	println2(f"wsafefuzz: {elapsed_ms / 1000} s, {jobs} job(s), {st.compiles} compiles of up to {st.batch} programs")
	string_append(b, f"accepted: {st.accepted} ({wsf_percent(st.accepted, st.generated)}%)\n")
	string_append(b, f"rejected: {st.rejected}\n")
	string_append(b, f"programs that drew against the model: {st.risky_generated} generated, {st.risky_accepted} accepted\n")
	string_append(b, f"accepted programs that returned 0: {st.clean}\n")
	string_append(b, f"accepted programs that ended in a checked trap: {st.trapped}\n")
	if (st.memcheck): string_append(b, f"Memcheck runs: {st.memcheck_runs}\n")
	else: string_append(b, c"Memcheck runs: 0 (skipped: no Valgrind, or --no-memcheck; leaks at exit are not checked)\n")
	string_append(b, f"findings: {st.findings}\n")
	for i in range(st.finding_kinds.length):
		string_append(b, f"  {st.finding_kinds[i]}: {st.finding_counts[i]}, first {st.finding_first[i]}\n")
	string_append(b, c"rejections by message:\n")
	list[int] shown = new list[int]
	for i in range(st.reject_messages.length): shown.push(0)
	for round in range(12):
		int best = -1
		for i in range(st.reject_messages.length):
			if (shown[i]): continue
			if ((best < 0) || (st.reject_counts[i] > st.reject_counts[best])): best = i
		if (best < 0): break
		shown[best] = 1
		string_append(b, f"  {st.reject_counts[best]}  {st.reject_messages[best]}\n")
	string_append(b, c"feature coverage (programs generated / accepted):\n")
	for i in range(sg_feature_count()):
		string_append(b, f"  {sg_feature_name(i)}: {st.feature_generated[i]} / {st.feature_accepted[i]}\n")
	print(b.data)
	string_append(b, c"verdicts:\n")
	string_append(b, wsf_sorted_verdicts(st.verdicts.data))
	wf_write(f"{st.out}/summary.txt", b.data)
	string_free(b)


# Two summaries describe the same campaign when their verdict lists are
# equal: the same case numbers with the same outcome each.
int wsf_compare(char* left_path, char* right_path):
	char* left = file_read_text(left_path)
	char* right = file_read_text(right_path)
	if (left == 0): wsf_fail(f"cannot read {left_path}")
	if (right == 0): wsf_fail(f"cannot read {right_path}")
	int a = index_of(left, c"verdicts:\n")
	int b = index_of(right, c"verdicts:\n")
	if ((a < 0) || (b < 0)): wsf_fail(c"a summary has no verdict list")
	if (strcmp(left + a, right + b) != 0):
		println(c"wsafefuzz: the two runs differ")
		return 1
	println(c"wsafefuzz: same programs, same verdicts")
	return 0


int wsf_check(wsf_state* st, char* path, char* expect, int quiet):
	char* text = file_read_text(path)
	if (text == 0): wsf_fail(f"cannot read {path}")
	string_builder* log = string_new()
	int accepted = 0
	int ending = 0
	char* note = c""
	char* kind = wsf_program(st, st.variant, text, &accepted, log, &ending, &note)
	if (kind == 0):
		if (quiet == 0):
			if ((accepted == 0) && st.unchecked): println(f"not accepted by the compiler: {note}")
			else if (accepted == 0): println(f"not accepted by --safe: {note}")
			else if (ending == 1): println(f"accepted, no finding (checked trap: {note})")
			else: println(c"accepted, no finding")
		return 3
	if (quiet == 0): println(f"finding: {kind}")
	if ((expect != 0) && (strcmp(expect, kind) != 0)): return 3
	return 0


int wsf_minimize(wsf_state* st, char* path, char* self):
	char* text = file_read_text(path)
	if (text == 0): wsf_fail(f"cannot read {path}")
	string_builder* log = string_new()
	int accepted = 0
	int ending = 0
	char* note = c""
	char* kind = wsf_program(st, st.variant, text, &accepted, log, &ending, &note)
	if (kind == 0): wsf_fail(f"{path} is not a finding")
	char* out = f"{st.out}/{path_basename(path)}.min.w"
	unlink(out)
	list[char*] argv = new list[char*]
	argv.push(st.compiler)
	argv.push(c"reduce")
	argv.push(path)
	argv.push(c"-o")
	argv.push(out)
	argv.push(c"--max-tests")
	argv.push(c"4000")
	argv.push(c"--timeout-ms")
	argv.push(c"120000")
	argv.push(c"--")
	argv.push(self)
	argv.push(c"--out")
	argv.push(f"{st.out}/minimize")
	argv.push(c"--compiler")
	argv.push(st.compiler)
	argv.push(c"--wgrind")
	argv.push(st.wgrind)
	if (st.memcheck == 0): argv.push(c"--no-memcheck")
	if (st.unchecked): argv.push(c"--unchecked")
	argv.push(c"--variant")
	argv.push(itoa(st.variant))
	argv.push(c"--quiet")
	argv.push(c"--expect")
	argv.push(kind)
	argv.push(c"--check")
	argv.push(c"{}")
	int saved_timeout = st.timeout_ms
	st.timeout_ms = 0
	wsf_run* run = wsf_exec(st, argv, 0)
	st.timeout_ms = saved_timeout
	print(run.stdout_text)
	print2(run.stderr_text)
	if (path_exists(out) == 0): wsf_fail(f"bin/wv2 reduce wrote no {out} (status {run.status})")
	char* reduced = file_read_text(out)
	println(f"finding: {kind}")
	println(f"minimized: {strlen(reduced)} bytes, written to {out}")
	println(c"--- program")
	print(reduced)
	return 0


int main(int argc, int argv):
	args_init(argc, argv)
	char* out = 0
	char* compiler = c"bin/wv2"
	char* wgrind = c"bin/wgrind"
	char* check = 0
	char* minimize = 0
	char* expect = 0
	char* compare_left = 0
	char* compare_right = 0
	int seed = -1
	int cases = -1
	int seconds = -1
	int jobs = 1
	int batch = 8
	int variant = 0
	int worker = -1
	int print_case = -1
	int fail_on_findings = 0
	int min_accept = 0
	int timeout_ms = 20000
	int no_memcheck = 0
	int unchecked = 0
	int quiet = 0
	int i = 1
	while (i < args_count()):
		char* a = args_get(i)
		int has_next = i + 1 < args_count()
		char* v = c""
		if (has_next): v = args_get(i + 1)
		int takes = 1
		if (strcmp(a, c"--fail-on-findings") == 0):
			fail_on_findings = 1
			takes = 0
		elif (strcmp(a, c"--no-memcheck") == 0):
			no_memcheck = 1
			takes = 0
		elif (strcmp(a, c"--unchecked") == 0):
			unchecked = 1
			takes = 0
		elif (strcmp(a, c"--quiet") == 0):
			quiet = 1
			takes = 0
		elif (has_next == 0): wsf_fail(f"{a} needs a value (or is unknown)")
		elif (strcmp(a, c"--out") == 0): out = v
		elif (strcmp(a, c"--seed") == 0): seed = atoi(v)
		elif (strcmp(a, c"--cases") == 0): cases = atoi(v)
		elif (strcmp(a, c"--seconds") == 0): seconds = atoi(v)
		elif (strcmp(a, c"--jobs") == 0): jobs = atoi(v)
		elif (strcmp(a, c"--batch") == 0): batch = atoi(v)
		elif (strcmp(a, c"--variant") == 0): variant = atoi(v)
		elif (strcmp(a, c"--worker") == 0): worker = atoi(v)
		elif (strcmp(a, c"--compiler") == 0): compiler = v
		elif (strcmp(a, c"--wgrind") == 0): wgrind = v
		elif (strcmp(a, c"--timeout-ms") == 0): timeout_ms = atoi(v)
		elif (strcmp(a, c"--min-accept") == 0): min_accept = atoi(v)
		elif (strcmp(a, c"--print") == 0): print_case = atoi(v)
		elif (strcmp(a, c"--check") == 0): check = v
		elif (strcmp(a, c"--minimize") == 0): minimize = v
		elif (strcmp(a, c"--expect") == 0): expect = v
		elif (strcmp(a, c"--compare") == 0):
			if (i + 2 >= args_count()): wsf_fail(c"--compare needs two summary files")
			compare_left = v
			compare_right = args_get(i + 2)
			takes = 2
		else: wsf_fail(f"unknown option {a}")
		i = i + 1 + takes
	if (seed < 0):
		seed = 1
		char* env_seed = env_get(c"WFUZZ_SEED")
		if ((env_seed != 0) && (strlen(env_seed) > 0)): seed = atoi(env_seed)
	if (compare_left != 0): return wsf_compare(compare_left, compare_right)
	if (print_case >= 0):
		sg_program* program = sg_generate(seed, print_case)
		print(sg_standalone(program))
		return 0
	if (out == 0): wsf_fail(c"--out is required")
	if (jobs < 1): jobs = 1
	wsf_state* st = wsf_state_new(out)
	st.seed = seed
	st.compiler = compiler
	st.wgrind = wgrind
	st.timeout_ms = timeout_ms
	st.unchecked = unchecked
	if ((batch < 1) || (batch > 16)): wsf_fail(c"--batch takes 1 to 16")
	st.batch = batch
	st.variant = variant
	if (no_memcheck || (process_which(c"valgrind") == 0)): st.memcheck = 0
	if (check != 0):
		wsf_use_work(st, f"{out}/work/check{getpid()}")
		return wsf_check(st, check, expect, quiet)
	if (minimize != 0):
		wsf_use_work(st, f"{out}/work/minimize")
		return wsf_minimize(st, minimize, args_get(0))
	if ((cases < 0) && (seconds < 0)):
		seconds = 300
		char* env_seconds = env_get(c"WFUZZ_SECONDS")
		if (env_seconds != 0): seconds = atoi(env_seconds)
	int started = process_monotonic_ms()
	if (worker >= 0):
		wsf_use_work(st, f"{out}/work/{worker}")
		int b = worker
		while ((cases < 0) || (b * st.batch < cases)):
			if ((seconds >= 0) && (process_monotonic_ms() - started >= seconds * 1000)): break
			int count = st.batch
			if ((cases >= 0) && (b * st.batch + count > cases)): count = cases - b * st.batch
			wsf_batch(st, b, b * st.batch, count)
			b = b + jobs
		wsf_write_stats(st, f"{st.work}/stats.txt")
		return 0
	wsf_mkdir(out)
	wsf_mkdir(f"{out}/work")
	wsf_mkdir(f"{out}/findings")
	list[process*] kids = new list[process*]
	for k in range(jobs):
		unlink(f"{out}/work/{k}/stats.txt")
		list[char*] command = new list[char*]
		command.push(args_get(0))
		for j in range(1, args_count()): command.push(args_get(j))
		command.push(c"--worker")
		command.push(itoa(k))
		char** vector = strv_new(command.length + 1)
		for j in range(command.length): strv_set(vector, j, command[j])
		process* kid = process_spawn(args_get(0), vector, spawn_options_new())
		if (kid == 0): wsf_fail(c"cannot start a worker")
		kids.push(kid)
	for process* kid in kids: process_wait(kid)
	for k in range(jobs): wsf_merge_stats(st, f"{out}/work/{k}/stats.txt")
	wsf_summary(st, process_monotonic_ms() - started, jobs)
	int failed = 0
	if (fail_on_findings && (st.findings > 0)): failed = 1
	if ((min_accept > 0) && (wsf_percent(st.accepted, st.generated) < min_accept)):
		println2(f"wsafefuzz: only {wsf_percent(st.accepted, st.generated)}% of the programs were accepted (--min-accept {min_accept}); the generator needs steering")
		failed = 1
	return failed
