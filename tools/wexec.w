/*
wexec: the W-native build executor — the replacement for the old Makefile.

wexec reads a static JSON manifest (by default generated in memory from
build.base.json and the source tree, tools/manifest_source.w) describing
build/test targets, resolves their dependency DAG depth-first, and runs
each target's steps as child processes via lib.process. It deliberately
knows nothing about W itself: the manifest spells out every command, so
porting a Makefile rule was a mechanical transcription and the executor
core stays small enough to trust.

Manifest shape:

{
	"dirs": ["bin"],
	"targets": [
		{
			"name": "hello",
			"deps": ["wv2"],
			"steps": [
				{"cmd": ["bin/wv2", "tests/hello.w", "-o", "bin/hello"]},
				{"cmd": ["bin/hello"], "expect_stdout": "hello, world!"}
			]
		}
	]
}

Step fields: "atomic_output" (one output argument to stage privately and
publish by rename after a successful step; relative to cwd if set), "cmd"
(argv, required; argv[0] is resolved against PATH when it contains no slash), "stdin" (text piped to the child),
"expect_stdout" / "expect_stderr" (a substring — or array of
substrings — the captured stream must contain), "reject_stdout" /
"reject_stderr" (substring(s) that must NOT appear, the manifest's
version of "! grep -q"), "expect_fail" (the step must exit nonzero,
the manifest's version of Make's "! cmd"), "expect_status" (an exact
exit code), "stdout_file" / "stderr_file" (write the captured stream
to a path, replacing shell "> file" redirects), "env" (["NAME=value",
...] set for the child, replacing "NAME=value cmd"), "cwd" (the child's
working directory; argv[0] still resolves from wexec's own), "expect_signal"
(the step must die from a signal: decoded status 129..255, the shell's
"test $? -ge 128"), and "timeout_ms"
(absent = the 900000 ms default, which the WEXEC_STEP_TIMEOUT_MS
environment variable replaces; 0 or negative = no timeout; expiry
SIGKILLs the child and fails the step with a distinct timed-out error).
An explicit "sandbox": "cell" instead runs a static x64 ELF through wvmd
("vm_socket" or WVM_SOCKET); optional "vm_template" reuses a daemon handle.
The guest has seeded single-thread syscall services, no filesystem/network
capabilities, a 1 MiB limit per output stream and bounded text stdin. Sandbox
steps reject cwd/env/atomic_output and --trace; no host fallback is allowed.
Their default timeout is capped at 600000 ms; explicit timeouts must be
1..600000. Ordinary capture/expectation fields keep their existing behavior.

See docs/projects/wexec.md, "Run-step timeouts and child cleanup", for
the cleanup half: on platforms with process groups each worker leads a
fresh group, swept with SIGKILL right after the worker is reaped and
again from the SIGHUP/SIGINT/SIGTERM handler, so step children and
grandchildren never outlive the build.

Every target runs at most once per invocation. Targets that declare
"inputs" (a list of files and directory prefixes ending in "/") are
cached by content hash: when the hash of the target definition, its
input files and its dependencies' keys matches the stamp left in
bin/.wexec_cache/ — and every declared "outputs" file exists — the
target is skipped. For a cacheable target whose steps compile W roots,
the roots' per-arch import closures ('bin/wv2 deps', cached in
bin/.wexec_deps_cache) replace the .w files found under input directory
prefixes, so a W edit invalidates exactly the targets whose closures
contain it (see the deps-driven cache keys section below). Targets
without "inputs" behave like make-style FORCE targets: requesting them
always runs them. A step's captured stdout/stderr is re-emitted after
the step finishes, so output is visible but not interleaved live.

Usage: wexec [-f manifest.json] [--list [--json]] [--explain-cache target]
             [--no-cache] [--keep-going] [--debug-alloc[-only][=list]] [--ordered-output] [--shard I/N] [--shard-costs path] [--timings path] [-j N] target...
       wexec [-f manifest.json] --remote=<host> [--remote-dir=<dir>] target...

Direct-file UX (issue #323 stage 1): in place of a target name, wexec
also accepts a bare "<file>.w" or a "[selector] <file>.w" pair (e.g.
"x64 path/to/file.w") naming a W source instead of a manifest target.
When an existing target's own compile step already builds that file for
that selector, wexec runs that target exactly as if it had been named
directly. Otherwise wexec synthesizes a throwaway target: compile the
file to bin/<stem> (bin/<stem>_<selector> for a non-default selector),
then run the result when the file is a "*_test.w". The synthesized
target declares "inputs": [<file>], so it gets the same content-hash
(and, once bin/wv2 exists, deps-driven closure) caching as any other
cacheable target above — a repeat invocation with nothing changed is a
cache hit. See the "Direct-file UX" section further down for the
implementation.

A failed target normally stops all scheduling (fail-fast); the epilogue
then reports how many targets were never attempted. With --keep-going a
failure only poisons its dependents: independent subgraphs keep running,
dependents of a failed target are skipped, and a summary on stderr names
every failed and skipped target. Either way wexec exits nonzero when
anything failed.

With --debug-alloc the programs a target compiles and then runs get
W_DEBUG_ALLOC=1 (the guard-page allocator, lib/memory_debug.w); the
compiler, the tools, test programs that start other programs, and the
targets listed in
tools/debug_alloc_exclude.txt (or the list --debug-alloc=<path> names)
do not. --debug-alloc-only also leaves out every target that the rule
changes nothing in, apart from what the others depend on.
tools/wexec_debug_alloc.w has the rule;
'./wbuild --debug-alloc-only --keep-going tests' is the nightly run.

Under -j > 1 the default scheduler still streams only the oldest
in-flight target live and holds later ones back until it is their turn,
so a target that finishes early can end up flushed immediately after an
unrelated target's failure with no separator between them — easy to
misread as one target's output. --ordered-output buffers each target's
whole step output (stdout and stderr, in step order) instead of
streaming any of it, and prints it as a single block, headed by a
"wexec: --- <target> ---" line, the moment that target finishes
(completion order, not start order). Default (streaming) output is
unaffected by the flag's existence.

Shared remote cache: when the environment variable W_CACHE_URL is set,
a target whose local cache misses tries a GET against that URL before
running its steps, and (only with W_CACHE_PUSH=1, what CI sets) PUTs
its bundle back after a successful run. With neither variable set this
is byte-for-byte the pre-existing behavior; see the "Shared remote
build cache" comment just above wexec_launch for the protocol and
bundle format.

Two introspection flags, both read-only (no steps run): "--list --json"
prints one NDJSON object per target — {"name", "step_count", "deps",
"compile_roots", "shells_out", "generate_exclude"} — instead of the
plain newline-separated names bare --list prints; bare --list is
unchanged. "--explain-cache <target>" prints, in human-readable form,
whether that target is cacheable and, when it isn't because some
dependency never stores a cache key of its own (see the deps-driven
cache keys section above and wexec_cache_key below — a dependency
without "inputs" is a FORCE target and disables caching for every
target downstream of it, silently, with no diagnostic), the specific
dependency and chain that breaks it.

A third, Linux-only introspection mode, "--trace <target> [--hermetic]"
(issue #251 Direction 2), runs the target's own steps under ptrace and
reports every file they successfully opened for reading against the
target's declared input set (the same "inputs" plus deps-driven
compile-root closures --explain-cache and the cache key above already
treat as this target's inputs) -- an audit surface that runs no build
step differently and changes nothing about a plain `wexec <target>`.
See tools/wexec_trace.w for the ptrace mechanism and its documented
noise filter.

Remote execution (issue #487), "--remote=<host> [--remote-dir=<dir>]
target...", runs the requested targets on another host over ssh: wexec
ships their declared input closure (content addressed, so a repeat run
uploads only what changed), runs them there with the host's ./wbuild in
a tree holding only the shipped files, and brings the declared outputs
back as a WBUN1 bundle that fills the local stamps (and, with
W_CACHE_PUSH=1, the shared cache). "--write-bundle <path> target..." is
the host half. See the "Remote execution" block comment above
wexec_remote_execute.

Before running any requested target's steps through the ordinary
scheduler (wexec_execute), wexec takes an advisory single-writer lock on
its managed bin/ directory (bin/.wexec_lock, O_CREAT|O_EXCL, stale-pid
reclaim) so a second overlapping invocation in the same worktree fails
fast with a clear message instead of both processes writing/executing
the same bin/wv2. See the block comment above wexec_lock_file (just
before main) for the full design, including why wexec's own nested
test-harness invocations share the lock but can run concurrently. "--list",
"--explain-cache" and "--trace" return before that point and never take the lock: the first
two run no steps at all, and --trace's own ptrace-wrapped step runner
(tools/wexec_trace.w) is a deliberately out-of-scope manual audit path,
not part of the ordinary build/test flow this lock protects.

Design notes: docs/projects/wexec.md
*/
import lib.lib
import lib.env
import lib.file
import lib.process
import lib.stat
import lib.stream
import lib.utf8
import structures.string
import structures.json
import tools.__arch__.wexec_platform
import tools.__arch__.wexec_remote_http
import tools.wexec_trace
import tools.manifest_source
import tools.manifest_host
import tools.manifest_json
import tools.deps_cache
import lib.str
import lib.dir
import tools.__arch__.wexec_sandbox
import tools.wexec_debug_alloc

const int wexec_cache_timeout_ms = 3000


json_value* wexec_manifest
map[char*, json_value*] wexec_targets  # name -> json_value* of the target object
map[char*, int] wexec_states        # name -> 0 unvisited / 1 visiting / 2 collected
map[char*, char*] wexec_keys        # name -> char* cache key, for targets with "inputs"
map[char*, int] wexec_started       # name -> 1 once launched (or completed inline)
map[char*, int] wexec_finished      # name -> 1 once successfully finished
list[char*] wexec_names      # manifest order, for --list
list[char*] wexec_closure    # requested targets + deps, dependency order
int wexec_completed          # targets finished this invocation
int wexec_no_cache           # --no-cache: never skip cached targets
int wexec_keep_going         # --keep-going: schedule past failed targets
int wexec_debug_alloc        # --debug-alloc (1) or --debug-alloc-only (2): programs under test run with W_DEBUG_ALLOC=1
int wexec_ordered_output     # --ordered-output: buffer each target's output, print atomically in completion order
int wexec_jobs               # max targets in flight (-j), default nproc
map[char*, int] wexec_broken    # name -> 1 once failed or skipped (--keep-going)
list[char*] wexec_failed_list   # failed targets, in completion order
list[char*] wexec_skipped_list  # targets skipped behind a failed dependency
list[char*] wexec_fail_lines    # fail-fast: "wexec: failed: ..." lines, repeated by the epilogue
int wexec_lock_held             # 1 once *this* process created (and must remove) bin/.wexec_lock
int wexec_groups_active         # 1 when run-step process-group cleanup is on: the outermost invocation, on a platform with process groups
int wexec_worker_group          # worker side: 1 once this worker leads its own process group
int* wexec_live_worker_pids     # fixed slot table of live (unreaped) worker pids, swept by wexec_on_termination
int wexec_live_worker_cap       # slots in wexec_live_worker_pids; 0 until groups are activated (and in workers)
int wexec_gen_gate              # 1 when this run builds the "generated" umbrella first
map[char*, int] wexec_gen_members  # "generated"'s own closure, which the gate never holds back
map[char*, int] wexec_gen_outputs  # outputs its direct members declare
int wexec_gen_outputs_loaded      # 1 once wexec_gen_outputs is filled
int wexec_shard_index
int wexec_shard_count
char* wexec_shard_costs_path
map[char*, int] wexec_shard_costs
wstream* wexec_timings_stream
map[char*, int] wexec_target_timing_active
map[char*, int] wexec_target_started_ms
map[char*, int] wexec_target_elapsed_ms
map[char*, char*] wexec_target_status
map[char*, char*] wexec_target_cache
int wexec_timings_started_ms
int wexec_timings_error
char* wexec_remote_host          # --remote=<host>: run the requested targets there (issue #487)
char* wexec_remote_dir_arg       # --remote-dir=<dir> on that host


void wexec_timings_record(char* name, char* status);
int wexec_collect_closure(char* name);
int wexec_is_generated_output(char* path);


void wexec_error(char* message):
	wstream* err = stderr_writer()
	stream_write_cstr(err, c"wexec: error: ")
	stream_write_line(err, message)
	stream_flush(err)


# Error messages are built with f-strings and handed to char* consumers
# through cstr() (#146). The f-string result is caller-owned; on these
# failure paths the process is about to exit nonzero, so letting exit
# reclaim the bytes matches the ownership story in
# docs/projects/template_strings.md.
void wexec_error2(char* message, char* detail):
	wexec_error(cstr(f"{message}{detail}"))


void wexec_usage():
	wstream* err = stderr_writer()
	stream_write_line(err, c"usage: wexec [-f manifest.json] [--list [--json]] [--explain-cache target] [--no-cache] [--keep-going] [--debug-alloc[-only][=list]] [--ordered-output] [--shard I/N] [--shard-costs path] [--timings path] [-j N] target...")
	stream_write_line(err, c"       wexec [-f manifest.json] ... [selector] <file>.w")
	stream_write_line(err, c"       wexec [-f manifest.json] --trace target [--hermetic]")
	stream_write_line(err, c"       wexec [-f manifest.json] --remote=<host> [--remote-dir=<dir>] [--no-cache] [--keep-going] target...")
	stream_flush(err)


int wexec_step_timeout_loaded
int wexec_step_timeout_default


# Default per-step timeout: 900000 ms (15 minutes), generous enough for
# the slowest legitimate steps (cold self-host compiles, cold
# 'bin/wtest' deps-closure passes) while still turning a deadlocked
# test into a bounded, actionable failure instead of a silent hang
# (docs/projects/ai_tooling_next_steps.md, 2026-07-28). The
# WEXEC_STEP_TIMEOUT_MS environment variable replaces the default for
# every step without its own "timeout_ms" (0 or negative disables the
# default entirely -- the escape hatch for pathologically slow hosts,
# e.g. builds under an emulated seed); being an environment variable it
# is inherited by nested wexec runs.
int wexec_default_step_timeout_ms():
	if (wexec_step_timeout_loaded == 0):
		wexec_step_timeout_loaded = 1
		wexec_step_timeout_default = 900000
		char* raw = env_get(c"WEXEC_STEP_TIMEOUT_MS")
		if (raw != 0):
			if (raw[0] != 0): wexec_step_timeout_default = atoi(raw)
	return wexec_step_timeout_default


# Effective timeout for one step: an explicit "timeout_ms" always wins
# (0 or negative = this step opts out of timeouts entirely); an absent
# field falls back to the default above.
int wexec_step_timeout_ms(json_value* step):
	return jfield_int(step, c"timeout_ms", wexec_default_step_timeout_ms())


/* Content-hash caching.

A target that declares "inputs" gets a cache key: a SHA-256 hash (D3-1;
lib.sha256, see docs/projects/wexec.md) over its serialized definition,
its dependencies' cache keys and the contents of every input file
(directory entries ending in "/" are walked recursively). The key is
stamped into bin/.wexec_cache/<name> after a successful run; a matching
stamp plus existing "outputs" files lets the next invocation skip the
target. A target whose dependency has no cache key (a FORCE-style
target) is never cacheable, because a fresh dependency run may have
changed what this target consumes.

The digest widened from a 32-hex-char pair of rolling hashes to a
64-hex-char SHA-256 hex string, so a stamp file or bin/.wexec_deps_cache
"H " line written by the old format never equality-matches a freshly
computed key: it degrades to a plain cache miss (an ordinary rebuild),
never an error. */

void wexec_hash_file(deps_hash* h, char* path):
	int fd = open(path, 0, 0)
	if (fd < 0):
		deps_hash_cstr(h, c"<missing input>")
		return
	char* buffer = cast(char*, malloc(4096))
	int n = read(fd, buffer, 4096)
	while (n > 0):
		deps_hash_bytes(h, buffer, n)
		n = read(fd, buffer, 4096)
	free(buffer)
	close(fd)


int wexec_load_uint16(char* p):
	return (p[0] & 255) + ((p[1] & 255) << 8)


int wexec_dir_unhashed_warned


# One warning line per process, the first time a directory input is
# requested on a platform whose dirent record layout wexec_collect_dir
# cannot parse (see tools/__arch__/arm64_darwin/wexec_platform.w);
# silent after that, mirroring wexec_remote_warn.
void wexec_warn_dir_unhashed(char* path):
	if (wexec_dir_unhashed_warned): return
	wexec_dir_unhashed_warned = 1
	wstream* err = stderr_writer()
	stream_write_cstr(err, c"wexec: warning: directory inputs are not hashed on this platform (")
	stream_write_cstr(err, path)
	stream_write_line(err, c" treated as empty; cache keys will not track its contents)")
	stream_flush(err)


# Recursively collect regular files through lib/dir.w's per-target
# record decoder. Darwin discovery is qualified by mac_build_test.
void wexec_collect_dir(char* path, list[char*] files):
	if (wexec_dirents_supported() == 0):
		wexec_warn_dir_unhashed(path)
		return
	dir_walk_files(path, files)


# Insertion sort: getdents order depends on filesystem state, and the
# hash must not.
void wexec_sort_strings(list[char*] files):
	int i = 1
	while (i < files.length):
		char* value = files[i]
		int j = i - 1
		while ((j >= 0) && (strcmp(files[j], value) > 0)):
			files[j + 1] = files[j]
			j = j - 1
		files[j + 1] = value
		i = i + 1


# Every real manifest target name is a bare identifier, so this is a
# byte-identical no-op for them; it only starts mattering for the
# direct-file UX's synthesized names (below), which embed a source path
# and so may contain '/' -- escaped here rather than by nesting
# directories under bin/.wexec_cache/, so the stamp stays a flat file.
#
# Stamps from a '-f' manifest are prefixed with that manifest's escaped
# path and '__': the wexec test fixtures run against the real bin/ and
# reuse real target names (tests/wexec/direct_file.json defines its own
# 'wv2'), and an unprefixed fixture stamp overwrote the real one, so the
# next ./wbuild after a suite run rebuilt bin/wv2 from the seed.
char* wexec_stamp_manifest   # escaped '-f' path, 0 for the default manifest


void wexec_stamp_append_escaped(string_builder* s, char* text):
	int i = 0
	while (text[i] != 0):
		char c = text[i]
		if ((c == '/') || (c == ':') || (c == 92)): string_append_char(s, '_')
		else: string_append_char(s, c)
		i = i + 1


char* wexec_stamp_path(char* name):
	string_builder* s = string_new()
	string_append(s, c"bin/.wexec_cache/")
	if (wexec_stamp_manifest != 0):
		wexec_stamp_append_escaped(s, wexec_stamp_manifest)
		string_append(s, c"__")
	wexec_stamp_append_escaped(s, name)
	char* path = s.data
	free(s)
	return path


/* Deps-driven cache keys (issue #251 Direction 1).

A target whose own steps compile W roots — 'bin/wv2 [selector] [flags]
<root>.w ... -o out' commands, or seed './w' compiles — is keyed on the
roots' transitive import closures, computed by shelling out to
'bin/wv2 deps [selector] <root>', instead of on the .w files found under
its declared "inputs" directory prefixes. Declared inputs still
contribute every explicitly listed file (seeds, scripts, run-time .w
fixtures) and every non-.w file found under directory prefixes (run-time
data like tests/asm/), so only the W-source over-approximation is
replaced by the exact per-root, per-arch closure. Targets without
"inputs" stay FORCE targets exactly as before: closures never make a
target cacheable that was not already opted in, because targets like
parser_generator_w_test depend on out-of-graph state (every tracked .w)
that no closure can see.

Closures are cached in bin/.wexec_deps_cache (tools/deps_cache.w, the
record format bin/wtest's cache uses too, SHA-256 digests here). A
record is reused while re-hashing its closure files reproduces its
digest. A root that fails to compile is cached as a failure keyed on
the root file's own content only, and retried once that changes; a
target with a failed root keeps the pre-closure key (declared inputs,
.w files included), so targets that compile intentionally-broken
fixtures behave exactly as before. Records are validated lazily, only
for roots the requested targets actually compile; the cache file is
rewritten after a run that recomputed anything, preserving untouched
records. When bin/wv2 does not exist, closures are skipped entirely and
every target keeps its pre-closure key. */

int wexec_deps_probed
int wexec_deps_wv2_ok


# Closures need bin/wv2; without it (a manifest run before any build)
# every target keeps its pre-closure key.
int wexec_deps_usable():
	if (wexec_deps_probed == 0):
		wexec_deps_probed = 1
		int fd = open(build_host_compiler(), 0, 0)
		if (fd >= 0):
			close(fd)
			wexec_deps_wv2_ok = 1
	return wexec_deps_wv2_ok


int wexec_selector_word(char* word):
	if (strcmp(word, c"x86") == 0): return 1
	if (strcmp(word, c"x64") == 0): return 1
	if (strcmp(word, c"arm64") == 0): return 1
	if (strcmp(word, c"arm64_android") == 0): return 1
	if (strcmp(word, c"arm64_darwin") == 0): return 1
	if (strcmp(word, c"arm64_ios") == 0): return 1
	if (strcmp(word, c"arm64_ios_sim") == 0): return 1
	if (strcmp(word, c"win64") == 0): return 1
	if (strcmp(word, c"wasm") == 0): return 1
	return 0


# The closure entry for one (arch, root), validated against current file
# contents or recomputed. entry.failed marks a root that did not
# compile; every failure is cached, keyed on the root's own content
# (a fixture that stays broken stays cheap).
deps_entry* wexec_deps_lookup(char* arch, char* root):
	char* id = deps_id(arch, root)
	deps_entry* entry = deps_cache_find(id)
	if ((entry != 0) && deps_entry_valid(entry, 1)):
		free(id)
		return entry
	char* blob = 0
	process_result* result = deps_run(id, 120000)
	if (result != 0):
		if (result.status == 0): blob = deps_blob(result.stdout_text)
		process_result_free(result)
	entry = deps_cache_record(id, blob)
	entry.vhash = deps_file_hash(build_host_compiler())
	free(id)
	return entry


# W compile roots of the target's own steps: 'bin/wv2 [selector] [flags]
# <root>.w ... -o out' (or seed './w' compiles), as parallel (arch, root)
# lists. Dependency targets' roots are not collected — their closures are
# already chained in through the dependency cache keys. A step's
# --import-root directories ride in its arch column, in order
# (tools/deps_cache.w, deps_arch_with_roots), so the closure is computed
# with the same roots and resolves the same files the compile does.
void wexec_deps_collect_roots(json_value* target, list[char*] archs, list[char*] roots):
	json_value* steps = jfield_array(target, c"steps")
	if (steps == 0): return
	int s = 0
	while (s < json_array_length(steps)):
		json_value* step = json_array_get(steps, s)
		s = s + 1
		if (step.type != json_type_object()): continue
		json_value* cmd = jfield_array(step, c"cmd")
		if (cmd == 0): continue
		int n = json_array_length(cmd)
		if (n < 2): continue
		json_value* program = json_array_get(cmd, 0)
		if (program.type != json_type_string()): continue
		if ((strcmp(program.string_value, c"bin/wv2") != 0) && (strcmp(program.string_value, c"./w") != 0) && (strcmp(program.string_value, c"bin/wv2_darwin") != 0) && (strcmp(program.string_value, c"./w_darwin") != 0) && (strcmp(program.string_value, c"bin/wv2_android") != 0) && (strcmp(program.string_value, c"./w_android") != 0)):
			continue
		int has_output = 0
		int i = 1
		while (i < n):
			json_value* piece = json_array_get(cmd, i)
			if (piece.type == json_type_string()):
				if (strcmp(piece.string_value, c"-o") == 0): has_output = 1
			i = i + 1
		if (has_output == 0): continue
		char* arch = deps_default_arch(program.string_value)
		json_value* first = json_array_get(cmd, 1)
		if (first.type == json_type_string()):
			if (wexec_selector_word(first.string_value)): arch = first.string_value
		list[char*] import_roots = new list[char*]
		i = 1
		while (i < n):
			json_value* root_piece = json_array_get(cmd, i)
			i = i + 1
			if (root_piece.type != json_type_string()): continue
			int width = deps_import_root_width(root_piece.string_value)
			if ((width == 2) && (i < n)):
				json_value* dir_piece = json_array_get(cmd, i)
				if (dir_piece.type == json_type_string()): import_roots.push(dir_piece.string_value)
				i = i + 1
			else if (width == 1): import_roots.push(root_piece.string_value + 14)
		if (import_roots.length > 0): arch = deps_arch_with_roots(arch, import_roots)
		i = 1
		while (i < n):
			json_value* piece = json_array_get(cmd, i)
			if (piece.type == json_type_string()):
				char* element = piece.string_value
				if ((strcmp(element, c"-o") == 0) || (deps_import_root_width(element) == 2)):
					i = i + 2
					continue
				if (ends_with(element, c".w")):
					archs.push(arch)
					roots.push(element)
			i = i + 1


# --debug-alloc (tools/wexec_debug_alloc.w): 1 when a program this
# compile step builds can start other programs, which is when its
# import closure contains lib/process.w. A root whose closure cannot be
# computed does not compile, so its step fails whatever this answers.
int wexec_step_spawns(json_value* step):
	if (wexec_deps_usable() == 0): return 0
	json_value* probe = json_object()
	json_value* steps = json_array()
	json_array_push(steps, json_clone(step))
	json_object_set(probe, c"steps", steps)
	list[char*] archs = new list[char*]
	list[char*] roots = new list[char*]
	wexec_deps_collect_roots(probe, archs, roots)
	int spawns = 0
	for r in range(roots.length):
		deps_entry* entry = wexec_deps_lookup(archs[r], roots[r])
		if ((entry.failed == 0) && (entry.blob != 0)):
			if (index_of(entry.blob, c"\nlib/process.w") >= 0): spawns = 1
	json_free(probe)
	return spawns


/* Direct-file UX (issue #323 stage 1).

'wexec [selector] <file>.w' (in place of a target name list) runs the
manifest target that already compiles <file>.w as its own root -- found
by scanning every target's own compile roots exactly like
wexec_deps_collect_roots does above, since "the target whose compile
root is that file" is precisely the (arch, root) pairs that function
extracts -- or, when no target compiles it, synthesizes a throwaway
compile(+run, for a *_test.w file) target for it. The synthesized
target declares "inputs": [<file>], so it goes through the exact same
content-hash (and, once bin/wv2 exists, deps-driven closure) caching as
any other declared-"inputs" target above: a repeat invocation with
nothing changed is a cache hit. Nothing here touches the loaded
manifest's own targets; the synthesized target is added to
wexec_targets/wexec_names for this process only. */

# The first manifest target (in manifest order) whose own compile steps
# build 'path' for 'arch', or 0. "Own" mirrors wexec_deps_collect_roots:
# a dependency's compile roots don't count, only the target's own.
char* wexec_find_target_for_root(char* arch, char* path):
	for char* name in wexec_names:
		json_value* target = wexec_targets.get(name, 0)
		if (target == 0): continue
		list[char*] archs = new list[char*]
		list[char*] roots = new list[char*]
		wexec_deps_collect_roots(target, archs, roots)
		int i = 0
		while (i < roots.length):
			# Compare arch words: a step's --import-root roots ride in
			# its arch column (wexec_deps_collect_roots)
			if ((strcmp(deps_arch_word(archs[i]), arch) == 0) && (strcmp(roots[i], path) == 0)):
				return name
			i = i + 1
	return 0


char* wexec_adhoc_basename(char* path):
	int i = 0
	int last = 0
	while (path[i] != 0):
		if (path[i] == '/'): last = i + 1
		i = i + 1
	return path + last


# The first (length - n) characters of text, as a fresh string.
char* wexec_adhoc_strip_suffix(char* text, int n):
	int keep = strlen(text) - n
	string_builder* s = string_new()
	for i in range(keep): string_append_char(s, text[i])
	char* out = s.data
	free(s)
	return out


# bin/<stem> for the default (x86) arch; a per-arch suffix otherwise, so
# e.g. 'foo_test.w' and 'x64 foo_test.w' never clobber each other's
# output (and so their cache entries stay independent). win64 keeps the
# ".exe" extension the rest of the win64 tooling expects.
char* wexec_adhoc_binary_path(char* arch, char* stem):
	if (strcmp(arch, c"x86") == 0): return cstr(f"bin/{stem}")
	if (strcmp(arch, c"win64") == 0): return cstr(f"bin/{stem}_win64.exe")
	return cstr(f"bin/{stem}_{arch}")


# The synthesized target's own "name": the bare path for the default
# arch (so "wexec: target <path>" reads naturally), "<arch>:<path>"
# otherwise. Never collides with a real manifest target name, which is
# always a bare identifier with neither '/' nor ':'.
char* wexec_adhoc_target_name(char* arch, char* path):
	if (strcmp(arch, c"x86") == 0):
		return path
	return cstr(f"{arch}:{path}")


json_value* wexec_make_adhoc_target(char* name, char* arch, char* path, char* binary):
	json_value* target = json_object()
	json_object_set(target, c"name", json_string(name))
	json_value* deps = json_array()
	json_array_push(deps, json_string(c"wv2"))
	# arm64/wasm run steps exec through bin/wrun (below); only a
	# manifest that defines the wrun target gets the dependency, so a
	# fixture manifest without it still resolves.
	int runs = ends_with(path, c"_test.w")
	int wrapped = (strcmp(arch, c"arm64") == 0) || (strcmp(arch, c"wasm") == 0)
	if (runs && wrapped && (wexec_targets.get(c"wrun", 0) != 0)):
		json_array_push(deps, json_string(c"wrun"))
	json_object_set(target, c"deps", deps)
	json_value* inputs = json_array()
	json_array_push(inputs, json_string(path))
	json_object_set(target, c"inputs", inputs)
	json_value* outputs = json_array()
	json_array_push(outputs, json_string(binary))
	json_object_set(target, c"outputs", outputs)

	json_value* compile_cmd = json_array()
	json_array_push(compile_cmd, json_string(c"bin/wv2"))
	json_array_push(compile_cmd, json_string(arch))
	json_array_push(compile_cmd, json_string(path))
	json_array_push(compile_cmd, json_string(c"-o"))
	json_array_push(compile_cmd, json_string(binary))
	json_value* compile_step = json_object()
	json_object_set(compile_step, c"cmd", compile_cmd)
	json_value* steps = json_array()
	json_array_push(steps, compile_step)

	# arm64_darwin never gets a run step -- no runner executes Mach-O on
	# Linux, mirroring wbuildgen's compile-only X_darwin twins; every
	# other arch runs the binary straight or through the same wrapper
	# tools/wbuildgen.w's wbg_make_target uses for its conventional
	# twins.
	int apple = (strcmp(arch, c"arm64_darwin") == 0) || (strcmp(arch, c"arm64_ios") == 0) || (strcmp(arch, c"arm64_ios_sim") == 0)
	int android_cross = strcmp(arch, c"arm64_android") == 0 && build_host_android() == 0
	if (ends_with(path, c"_test.w") && (apple == 0) && android_cross == 0):
		json_value* run_cmd = json_array()
		if (strcmp(arch, c"arm64") == 0):
			json_array_push(run_cmd, json_string(c"bin/wrun"))
			json_array_push(run_cmd, json_string(c"arm64"))
		else if (strcmp(arch, c"wasm") == 0):
			json_array_push(run_cmd, json_string(c"bin/wrun"))
			json_array_push(run_cmd, json_string(c"wasm"))
		else if (strcmp(arch, c"win64") == 0): json_array_push(run_cmd, json_string(c"wine"))
		json_array_push(run_cmd, json_string(binary))
		json_value* run_step = json_object()
		json_object_set(run_step, c"cmd", run_cmd)
		json_array_push(steps, run_step)

	json_object_set(target, c"steps", steps)
	if (build_host_android()):
		manifest_host_commands_for(target, 0, c"bin/wv2_android", c"arm64_android")
		if (runs && strcmp(arch, c"arm64_android") != 0):
			json_object_set(target, c"host_unavailable", json_string(c"test runtime is not native Android; use an arm64_android target"))
	else if (build_host_darwin()):
		manifest_host_commands(target, 0)
		if (runs && strcmp(arch, c"arm64_darwin") != 0):
			json_object_set(target, c"host_unavailable", json_string(c"test runtime is not native macOS; use an arm64_darwin target"))
	return target


# Resolves "[<arch>] <path>.w" to a target name registered in
# wexec_targets -- an existing manifest target, or a freshly synthesized
# one -- or returns 0 after reporting an error (a missing file, or an
# absurd name collision). A leading "./" is tolerated, since shells and
# tab completion often add one.
char* wexec_resolve_direct_file(char* arch, char* path):
	if (starts_with(path, c"./")): path = path + 2
	int fd = open(path, 0, 0)
	if (fd < 0):
		wexec_error2(c"no such file: ", path)
		return 0
	close(fd)

	char* found = wexec_find_target_for_root(arch, path)
	if (found != 0):
		return found

	char* stem = wexec_adhoc_strip_suffix(wexec_adhoc_basename(path), 2)
	char* binary = wexec_adhoc_binary_path(arch, stem)
	char* name = wexec_adhoc_target_name(arch, path)
	if (name in wexec_targets):
		wexec_error2(c"ad-hoc target collides with an existing manifest target: ", name)
		return 0
	json_value* target = wexec_make_adhoc_target(name, arch, path, binary)
	wexec_targets[name] = target
	wexec_names.push(name)
	return name


int wexec_target_has_sandbox(json_value* target):
	json_value* steps = jfield_array(target, c"steps")
	if (steps == 0): return 0
	for i in range(json_array_length(steps)):
		json_value* step = json_array_get(steps, i)
		if (step.type == json_type_object() && json_object_get(step, c"sandbox") != 0): return 1
	return 0


# Returns the target's cache key, or 0 when the target is not cacheable
# (sandbox state, no inputs, or a dependency without a key of its own).
# Dependencies must have finished before this is called.
char* wexec_cache_key(char* name, json_value* target):
	json_value* inputs = jfield_array(target, c"inputs")
	# A daemon handle is not an immutable image identity across restarts.
	# Always execute sandbox steps until the protocol provides that identity.
	if (inputs == 0 || wexec_target_has_sandbox(target)): return 0

	deps_hash h
	deps_hash_init(&h, 1)
	char* definition = json_stringify(target)
	deps_hash_cstr(&h, definition)
	free(definition)

	json_value* deps = jfield_array(target, c"deps")
	if (deps != 0):
		int i = 0
		while (i < json_array_length(deps)):
			json_value* dep = json_array_get(deps, i)
			if (dep.type == json_type_string()):
				char* dep_key = wexec_keys.get(dep.string_value, 0)
				if (dep_key == 0): return 0
				deps_hash_cstr(&h, dep_key)
			i = i + 1

	# Deps-driven keys: hash each compile root's import closure. A root
	# that fails 'bin/wv2 deps' disables closure keying for the whole
	# target (fixture targets compile intentionally-broken sources), and
	# the declared inputs below then contribute their .w files as before.
	list[char*] root_archs = new list[char*]
	list[char*] root_paths = new list[char*]
	if (wexec_deps_usable()): wexec_deps_collect_roots(target, root_archs, root_paths)
	int closures = root_paths.length > 0
	int r = 0
	while (r < root_paths.length):
		deps_entry* closure_entry = wexec_deps_lookup(root_archs[r], root_paths[r])
		if (closure_entry.failed): closures = 0
		r = r + 1
	if (closures):
		r = 0
		while (r < root_paths.length):
			deps_entry* keyed_entry = wexec_deps_lookup(root_archs[r], root_paths[r])
			deps_hash_cstr(&h, root_archs[r])
			deps_hash_cstr(&h, root_paths[r])
			deps_hash_cstr(&h, keyed_entry.digest)
			r = r + 1

	list[char*] files = new list[char*]
	int i = 0
	while (i < json_array_length(inputs)):
		json_value* entry = json_array_get(inputs, i)
		if (entry.type == json_type_string()):
			char* path = entry.string_value
			int n = strlen(path)
			if ((n > 0) && (path[n - 1] == '/')):
				char* dir = strclone(path)
				dir[n - 1] = 0
				if (closures):
					# The closure hashes above cover the W sources
					# exactly; a directory prefix now contributes only
					# its non-.w files (run-time data, fixtures).
					list[char*] walked = new list[char*]
					wexec_collect_dir(dir, walked)
					for char* found in walked:
						if (ends_with(found, c".w") == 0): files.push(found)
				else:
					list[char*] walked = new list[char*]
					wexec_collect_dir(dir, walked)
					for char* found in walked:
						if (wexec_is_generated_output(found) == 0): files.push(found)
				free(dir)
			else: files.push(path)
		i = i + 1
	wexec_sort_strings(files)
	for char* path in files:
		deps_hash_cstr(&h, path)
		wexec_hash_file(&h, path)
	return deps_hash_hex(&h)


# A cache hit needs a matching stamp and every declared output present.
int wexec_cache_fresh(char* name, char* key, json_value* target):
	char* stamp_path = wexec_stamp_path(name)
	char* stamp = file_read_text(stamp_path)
	free(stamp_path)
	if (stamp == 0): return 0
	int same = strcmp(stamp, key) == 0
	free(stamp)
	if (same == 0): return 0
	json_value* outputs = jfield_array(target, c"outputs")
	if (outputs != 0):
		int i = 0
		while (i < json_array_length(outputs)):
			json_value* output = json_array_get(outputs, i)
			if (output.type == json_type_string()):
				int fd = open(output.string_value, 0, 0)
				if (fd < 0): return 0
				close(fd)
			i = i + 1
	return 1


void wexec_cache_store(char* name, char* key):
	# Failure (usually EEXIST) is fine, like wexec_make_dirs.
	mkdir(c"bin", 493)
	mkdir(c"bin/.wexec_cache", 493)
	char* stamp_path = wexec_stamp_path(name)
	file_write_text(stamp_path, key)
	free(stamp_path)


/* --explain-cache <target> (docs/projects/ai_tooling_next_steps.md,
"Test selection" bullet 2): a static, read-only explanation of whether a
target can ever get a cache key, without running anything. It mirrors
wexec_cache_key's own gates rather than calling it, because the real
function needs its dependencies' wexec_keys entries already populated
by a run in progress; --explain-cache instead walks the "deps" graph
itself, treating a target as (recursively) cacheable exactly when it
declares "inputs", has no sandbox steps, and every dependency, transitively,
satisfies those gates too — which
is precisely the condition wexec_cache_key checks one dependency layer
at a time via wexec_keys.get(dep, 0). The documented trap: a dependency
with no "inputs" of its own is a FORCE target, never stores a key, and
so silently disables caching for everything downstream of it, with no
diagnostic at build time. */

int wexec_target_declares_inputs(json_value* target):
	return jfield_array(target, c"inputs") != 0


int wexec_target_dep_count(json_value* target):
	json_value* deps = jfield_array(target, c"deps")
	if (deps == 0): return 0
	return json_array_length(deps)


void wexec_reverse_strings(list[char*] items):
	int i = 0
	int j = items.length - 1
	while (i < j):
		char* tmp = items[i]
		items[i] = items[j]
		items[j] = tmp
		i = i + 1
		j = j - 1


# Shortest-path BFS over the "deps" graph reachable from 'start' (whose
# own "inputs" gate the caller already checked). Returns 1 and fills
# chain_out with [start, ..., broken] — the dependency path down to the
# first target without inputs or with sandbox steps — when reachable;
# returns 0, leaving chain_out empty, when every transitively reachable
# dependency declares "inputs" of its own. An unknown dependency name
# (a manifest bug reported elsewhere, at actual scheduling time) is
# skipped rather than treated as broken.
int wexec_explain_find_broken(char* start, list[char*] chain_out):
	map[char*, char*] parent = new map[char*, char*]
	map[char*, int] seen = new map[char*, int]
	list[char*] queue = new list[char*]
	seen[start] = 1
	queue.push(start)
	int qi = 0
	while (qi < queue.length):
		char* cur = queue[qi]
		qi = qi + 1
		json_value* cur_target = wexec_targets.get(cur, 0)
		if (cur_target == 0): continue
		if (strcmp(cur, start) != 0):
			if (wexec_target_declares_inputs(cur_target) == 0 || wexec_target_has_sandbox(cur_target)):
				char* node = cur
				while (node != 0):
					chain_out.push(node)
					node = parent.get(node, 0)
				wexec_reverse_strings(chain_out)
				return 1
		json_value* deps = jfield_array(cur_target, c"deps")
		if (deps != 0):
			int i = 0
			while (i < json_array_length(deps)):
				json_value* dep = json_array_get(deps, i)
				if (dep.type == json_type_string()):
					if (seen.get(dep.string_value, 0) == 0):
						seen[dep.string_value] = 1
						parent[dep.string_value] = cur
						queue.push(dep.string_value)
				i = i + 1
	return 0


int wexec_explain_cache(char* name):
	json_value* target = wexec_targets.get(name, 0)
	if (target == 0):
		wexec_error2(c"unknown target ", name)
		return 1
	wstream* out = stdout_writer()
	stream_write_cstr(out, c"wexec: explain-cache ")
	stream_write_line(out, name)
	if (wexec_target_has_sandbox(target)):
		stream_write_line(out, c"  not cacheable: sandbox state has no persistent image identity; every request runs it")
		stream_flush(out)
		return 0
	if (wexec_target_declares_inputs(target) == 0):
		stream_write_line(out, c"  declares \"inputs\": no")
		stream_write_line(out, c"  not cacheable: FORCE-style target (no \"inputs\"); every request runs it")
		stream_flush(out)
		return 0
	stream_write_line(out, c"  declares \"inputs\": yes")
	if (wexec_target_dep_count(target) == 0):
		stream_write_line(out, c"  no declared \"deps\": nothing else can block caching")
		stream_write_line(out, c"  cacheable: yes (still needs a matching stamp and existing \"outputs\" files to actually skip a run)")
		stream_flush(out)
		return 0
	list[char*] path = new list[char*]
	if (wexec_explain_find_broken(name, path)):
		string_builder* chain = string_new()
		int i = 0
		while (i < path.length):
			if (i > 0): string_append(chain, c" -> ")
			string_append(chain, path[i])
			i = i + 1
		stream_write_cstr(out, c"  dependency chain: ")
		stream_write_line(out, chain.data)
		string_free(chain)
		char* broken = path[path.length - 1]
		stream_write_cstr(out, c"  not cacheable: dependency '")
		stream_write_cstr(out, broken)
		if (wexec_target_has_sandbox(wexec_targets.get(broken, 0))):
			stream_write_line(out, c"' uses sandbox state with no persistent image identity, so it and its downstream targets run on every request")
		else: stream_write_line(out, c"' declares no \"inputs\" of its own (FORCE-style), so it never stores a cache key — every target downstream of it silently loses caching too, with no diagnostic at build time")
		stream_flush(out)
		return 0
	stream_write_line(out, c"  every declared dependency (transitively) declares \"inputs\" and can store a cache key")
	stream_write_line(out, c"  cacheable: yes (still needs a matching stamp and existing \"outputs\" files to actually skip a run)")
	stream_flush(out)
	return 0


# Windows: manifest commands name Linux-style binaries ("bin/wv2");
# resolve to the ".exe" sibling when the bare path does not exist.
# CreateProcessA does not append ".exe" to path-containing names.
char* wexec_resolve_exe_suffix(char* name):
	int fd = open(name, 0, 0)
	if (fd >= 0):
		close(fd)
		return name
	string_builder* exe = string_new()
	string_append(exe, name)
	string_append(exe, c".exe")
	fd = open(exe.data, 0, 0)
	if (fd >= 0):
		close(fd)
		char* resolved = exe.data
		free(exe)
		return resolved
	string_free(exe)
	return name


# execve accepts only files with an executable bit set, so a PATH
# candidate that is merely readable must not win the search: a readable
# non-executable file named like the command earlier on PATH (e.g. a
# pyvenv-style ~/.local/bin/env config file) would shadow the real
# binary and surface only as a bare "exit status 127"
# (docs/projects/ai_tooling_next_steps.md, 2026-07-19; the 127
# diagnostic itself names the skipped candidate via
# wexec_status_127_message below). lib has no
# access(2)/X_OK wrapper, so the bit comes from lib/stat.w's statx
# wrapper instead. Where statx is a stub returning -1 (darwin, win64 --
# lib/stat.w's header documents the arch stubs) every candidate would
# fail this check and PATH resolution would break wholesale, so a
# failed stat keeps the historical readable-implies-usable answer;
# on those platforms behavior is unchanged.
int wexec_candidate_is_executable(char* path):
	file_stat st
	if (file_stat_path(path, &st) != 0): return 1
	# 73 = 0111: executable by owner, group, or other.
	return (st.mode & 73) != 0


# Breadcrumbs from the most recent wexec_resolve_program call, consulted
# by wexec_status_127_message when the step then dies with exit status
# 127 (lib.process's execve-failed convention): which argv[0] was being
# resolved, the first readable but non-executable PATH candidate the
# search had to skip, and whether it ended with no usable candidate at
# all. A step resolves argv[0] immediately before spawning it, so these
# always describe the command whose status is being checked.
char* wexec_resolve_command    # argv[0] of the most recent resolution
char* wexec_resolve_unusable   # first readable but non-executable candidate skipped, 0 when none
int wexec_resolve_missed       # 1 when a PATH search ended with no usable candidate


# Remember the first readable but non-executable candidate the PATH
# search skipped, so a later exit-127 diagnostic can name it.
void wexec_resolve_note_unusable(char* candidate):
	if (wexec_resolve_unusable == 0): wexec_resolve_unusable = strclone(candidate)


# process_which_by's check for wexec: readable AND executable
# (wexec_candidate_is_executable above); a readable non-executable
# match is noted for the exit-127 diagnostic and the search continues
# down PATH.
int wexec_resolve_usable(char* candidate):
	if (process_path_readable(candidate) == 0): return 0
	if (wexec_candidate_is_executable(candidate)): return 1
	wexec_resolve_note_unusable(candidate)
	return 0


# execve does no PATH lookup, so commands like "cmp" or "grep" must be
# resolved here. Anything with a slash is used as-is (on Windows, after
# the ".exe" fallback).
char* wexec_resolve_program_search(char* name):
	wexec_resolve_command = name
	if (wexec_resolve_unusable != 0):
		free(wexec_resolve_unusable)
		wexec_resolve_unusable = 0
	wexec_resolve_missed = 0
	char* found = process_which_by(name, wexec_resolve_usable)
	if (found == name):
		if (os_windows()): return wexec_resolve_exe_suffix(name)
		return name
	if (found != 0):
		return found
	wexec_resolve_missed = 1
	return name


char* wexec_resolve_program_path   # what the most recent resolution handed to execve


# Records what the search produced, so a later exit-127 diagnostic can
# name the file execve was actually pointed at
# (wexec_status_127_message below).
char* wexec_resolve_program(char* name):
	wexec_resolve_program_path = wexec_resolve_program_search(name)
	return wexec_resolve_program_path


void wexec_echo_command(char** argv, int count):
	string_builder* line = string_new()
	string_append(line, c"$")
	for i in range(count):
		string_append(line, c" ")
		string_append(line, strv_get(argv, i))
	wstream* out = stdout_writer()
	stream_write_line(out, line.data)
	stream_flush(out)
	string_free(line)


void wexec_step_error(char* target_name, int step_index, char* message):
	wexec_error(cstr(f"target '{target_name}' step {step_index + 1}: {message}"))


# Re-emit the child's captured streams so build output stays visible.
void wexec_emit_output(process_result* result):
	if (result.stdout_length > 0): write(1, result.stdout_text, result.stdout_length)
	if (result.stderr_length > 0): write(2, result.stderr_text, result.stderr_length)


# A step that declares its command must fail ("expect_fail", or a
# nonzero "expect_status"). Such a command's failure output is fixture
# material the manifest author planned for, not a diagnostic — re-emitting
# it makes a green run look broken (wexec_test's intentional-failure
# fixtures print "wexec: error: ..." into a passing suite log).
int wexec_step_expects_failure(json_value* step):
	if (jfield_flag(step, c"expect_fail") || jfield_flag(step, c"expect_signal")): return 1
	json_value* wanted = json_object_get(step, c"expect_status")
	if (wanted != 0):
		if (wanted.type == json_type_int()):
			if (wanted.int_value != 0): return 1
	return 0


# Printed in place of the captured streams when an expected failure
# happened as declared, so the log states the failure was intentional.
void wexec_note_expected_failure(process_result* result):
	string_builder* line = string_new()
	string_append(line, c"wexec: expected failure (exit status ")
	string_append_int(line, result.status)
	if ((result.stdout_length > 0) || (result.stderr_length > 0)):
		string_append(line, c", output suppressed")
	string_append(line, c")")
	wstream* out = stdout_writer()
	stream_write_line(out, line.data)
	stream_flush(out)
	string_free(line)


# The "#!" interpreter path from a script's first line, or 0 when the
# file has none. Caller frees. Only the first 255 bytes are examined --
# more than enough for any real interpreter path.
char* wexec_shebang_interpreter(char* path):
	int fd = open(path, 0, 0)
	if (fd < 0): return 0
	char* buffer = cast(char*, malloc(256))
	int n = read(fd, buffer, 255)
	close(fd)
	if ((n < 3) || (buffer[0] != '#') || (buffer[1] != '!')):
		free(buffer)
		return 0
	buffer[n] = 0
	int i = 2
	while ((buffer[i] == ' ') || (buffer[i] == 9)): i = i + 1
	string_builder* s = string_new()
	while ((i < n) && (buffer[i] != ' ') && (buffer[i] != 9) && (buffer[i] != 10) && (buffer[i] != 13)):
		string_append_char(s, buffer[i])
		i = i + 1
	free(buffer)
	if (s.length == 0):
		string_free(s)
		return 0
	char* interp = s.data
	free(s)
	return interp


# The PT_INTERP path of a dynamically linked ELF executable, or 0 when
# the file is not an ELF or declares no interpreter. Caller frees. A
# missing ELF interpreter fails execve exactly like a missing "#!"
# interpreter and is this repo's most common mystery 127: the 32-bit
# dynamic tests (dynamic_test, c_import_*...) on a host without
# /lib/ld-linux.so.2 (CLAUDE.md's env-blocked list). Bounds are
# defensive throughout -- any malformed header just returns 0 and the
# caller falls back to the generic message.
char* wexec_elf_interpreter(char* path):
	int fd = open(path, 0, 0)
	if (fd < 0): return 0
	char* header = cast(char*, malloc(64))
	int n = read(fd, header, 64)
	if ((n < 52) || (header[0] != 127) || (header[1] != 'E') || (header[2] != 'L') || (header[3] != 'F')):
		free(header)
		close(fd)
		return 0
	int is64 = header[4] == 2
	int phoff = 0
	int phentsize = 0
	int phnum = 0
	if (is64):
		# e_phoff is 8 bytes at offset 32; real executables keep their
		# program headers in the low 2GB, so the low word is enough.
		phoff = load_int32(header + 32)
		phentsize = wexec_load_uint16(header + 54)
		phnum = wexec_load_uint16(header + 56)
	else:
		phoff = load_int32(header + 28)
		phentsize = wexec_load_uint16(header + 42)
		phnum = wexec_load_uint16(header + 44)
	free(header)
	if ((phoff <= 0) || (phentsize < 32) || (phentsize > 128) || (phnum <= 0) || (phnum > 64)):
		close(fd)
		return 0
	char* ph = cast(char*, malloc(phentsize))
	char* interp = 0
	int p = 0
	while ((p < phnum) && (interp == 0)):
		seek(fd, phoff + p * phentsize, 0)
		if (read(fd, ph, phentsize) == phentsize):
			# p_type == 3 is PT_INTERP; offset/filesz sit at 4/16
			# (ELF32) or 8/32 (ELF64, low words).
			if (load_int32(ph) == 3):
				int interp_off = load_int32(ph + 4)
				int interp_len = load_int32(ph + 16)
				if (is64):
					interp_off = load_int32(ph + 8)
					interp_len = load_int32(ph + 32)
				if ((interp_len > 1) && (interp_len < 256) && (interp_off > 0)):
					# p_filesz counts the trailing NUL; read and
					# NUL-terminate defensively either way.
					char* text = cast(char*, malloc(interp_len + 1))
					seek(fd, interp_off, 0)
					int got = read(fd, text, interp_len)
					if ((got > 0) && (text[0] == '/')):
						text[got] = 0
						interp = text
					else: free(text)
		p = p + 1
	free(ph)
	close(fd)
	return interp


# 127 is both lib.process's execve-failed convention and the shell's
# "command not found"; a bare "exit status 127" hides which one happened
# and where (docs/projects/ai_tooling_next_steps.md, 2026-07-19). Say
# what the most recent PATH resolution actually did: the readable but
# non-executable candidate it skipped, the plain nothing-found case, or
# — when resolution did produce a program (or argv[0] named a path
# directly) — what is wrong with the file execve was actually pointed
# at (missing, not executable, or a script whose "#!" interpreter is
# missing; a file that passes all three checks points back at the
# command itself).
char* wexec_status_127_message():
	char* base = c"command failed with exit status 127"
	if (wexec_resolve_missed):
		if (wexec_resolve_unusable != 0):
			return cstr(f"{base}: no executable '{wexec_resolve_command}' on PATH; skipped readable but non-executable {wexec_resolve_unusable}")
		return cstr(f"{base}: no executable '{wexec_resolve_command}' on PATH")
	if (wexec_resolve_unusable != 0):
		return cstr(f"{base}: PATH resolution skipped readable but non-executable {wexec_resolve_unusable}")
	# Resolution produced a concrete program (or argv[0] named a path
	# directly): examine that file and say why the exec plausibly
	# failed, instead of leaving a bare 127.
	char* program = wexec_resolve_program_path
	if (program != 0):
		int fd = open(program, 0, 0)
		if (fd < 0): return cstr(f"{base}: tried to exec {program}, which does not exist")
		close(fd)
		if (wexec_candidate_is_executable(program) == 0):
			return cstr(f"{base}: tried to exec {program}, which is not executable")
		char* interp = wexec_shebang_interpreter(program)
		if (interp != 0):
			int interp_fd = open(interp, 0, 0)
			if (interp_fd < 0):
				return cstr(f"{base}: tried to exec {program}, whose interpreter {interp} does not exist")
			close(interp_fd)
			free(interp)
		char* elf_interp = wexec_elf_interpreter(program)
		if (elf_interp != 0):
			int elf_fd = open(elf_interp, 0, 0)
			if (elf_fd < 0):
				# The repo's most common mystery 127: a dynamically
				# linked 32-bit test binary on a host without
				# /lib/ld-linux.so.2 (CLAUDE.md's env-blocked list).
				return cstr(f"{base}: tried to exec {program}, whose ELF interpreter {elf_interp} does not exist")
			close(elf_fd)
			free(elf_interp)
		return cstr(f"{base} (127 is the exec-failure convention, but {program} exists and is executable, so the command itself likely exited 127)")
	return cstr(f"{base} (127 is the exec-failure convention: the program may be missing, non-executable, or lack its script interpreter)")


int wexec_check_status(char* target_name, int step_index, json_value* step, process_result* result, int timeout_ms):
	if (result.status == process_status_timeout):
		# Distinct from a generic nonzero exit: names the limit (the
		# target and step come from wexec_step_error), so a deadlocked
		# test reads as exactly that instead of hanging the whole
		# invocation silently.
		wexec_step_error(target_name, step_index, cstr(f"command timed out after {timeout_ms} ms and was killed (a step's timeout_ms overrides the default; 0 disables)"))
		return 1
	if (result.status < 0):
		wexec_step_error(target_name, step_index, c"command could not be waited on")
		return 1
	json_value* wanted = json_object_get(step, c"expect_status")
	if (wanted != 0):
		if (wanted.type != json_type_int()):
			wexec_step_error(target_name, step_index, c"\"expect_status\" must be an integer")
			return 1
		if (result.status != wanted.int_value):
			wexec_step_error(target_name, step_index, cstr(f"command exited {result.status}, expected status {wanted.int_value}"))
			return 1
		return 0
	if (jfield_flag(step, c"expect_signal")):
		if (result.status < 129):
			wexec_step_error(target_name, step_index, cstr(f"command was expected to die from a signal (status 129-255) but exited {result.status}"))
			return 1
		return 0
	if (jfield_flag(step, c"expect_fail")):
		if (result.status == 0):
			wexec_step_error(target_name, step_index, c"command was expected to fail but exited 0")
			return 1
		return 0
	if (result.status != 0):
		if (result.status == 127):
			wexec_step_error(target_name, step_index, wexec_status_127_message())
		else:
			wexec_step_error(target_name, step_index, cstr(f"command failed with exit status {result.status}"))
		return 1
	return 0


# reject != 0 inverts the check: the needle must be absent.
int wexec_check_needle(char* target_name, int step_index, char* stream_name, char* text, char* needle, int reject):
	int found = contains(text, needle)
	if (reject == 0):
		if (found): return 0
	else:
		if (found == 0): return 0
	string_builder* s = string_new()
	string_append(s, c"expected ")
	string_append(s, stream_name)
	if (reject): string_append(s, c" to not contain: ")
	else: string_append(s, c" to contain: ")
	string_append(s, needle)
	wexec_step_error(target_name, step_index, s.data)
	string_free(s)
	return 1


# An expectation field may be a single substring or an array of them.
int wexec_check_expectation(char* target_name, int step_index, json_value* step, char* key, char* stream_name, char* text, int reject):
	json_value* value = json_object_get(step, key)
	if (value == 0): return 0
	if (value.type == json_type_string()):
		return wexec_check_needle(target_name, step_index, stream_name, text, value.string_value, reject)
	if (value.type != json_type_array()):
		wexec_error2(c"expectation must be a string or array of strings: ", key)
		return 1
	int i = 0
	while (i < json_array_length(value)):
		json_value* entry = json_array_get(value, i)
		if (entry.type != json_type_string()):
			wexec_error2(c"expectation array entries must be strings: ", key)
			return 1
		if (wexec_check_needle(target_name, step_index, stream_name, text, entry.string_value, reject)):
			return 1
		i = i + 1
	return 0


# "stdout_file" / "stderr_file": save the captured stream to a path,
# the manifest's version of a "> file" shell redirect.
int wexec_write_capture(char* target_name, int step_index, json_value* step, char* key, char* data, int length):
	char* path = jfield_string(step, key)
	if (path == 0): return 0
	# 577 = O_WRONLY | O_CREAT | O_TRUNC, 420 = rw-r--r--
	int fd = open(path, 577, 420)
	if (fd < 0):
		wexec_step_error(target_name, step_index, c"cannot write capture file")
		return 1
	int written = 0
	if (length > 0): written = write(fd, data, length)
	close(fd)
	if (written < length):
		wexec_step_error(target_name, step_index, c"short write to capture file")
		return 1
	return 0


char* wexec_read_file_bytes(char* path, int* out_len);


process_result* wexec_builtin_result(int status, string_builder* out):
	process_result* result = new process_result()
	result.status = status
	result.stdout_length = out.length
	result.stdout_text = out.data
	free(out)
	result.stderr_text = cast(char*, malloc(1))
	result.stderr_text[0] = 0
	result.stderr_length = 0
	return result


# Windows fallbacks for the two POSIX utilities the manifest's win64
# targets step through (verify_win: cmp, echo) when a plain Windows
# PATH has neither -- echo is a cmd.exe builtin, not a program, and cmp
# ships only with Git's usr/bin. Returns 0 for any other command, which
# keeps the ordinary "failed to spawn command" diagnostic.
process_result* wexec_windows_builtin(char** argv, int count):
	char* name = strv_get(argv, 0)
	string_builder* out = string_new()
	if (strcmp(name, c"echo") == 0):
		for i in range(1, count):
			if (i > 1): string_append_char(out, ' ')
			string_append(out, strv_get(argv, i))
		string_append_char(out, 10)
		return wexec_builtin_result(0, out)
	if ((strcmp(name, c"cmp") == 0) && (count == 3)):
		int alen = 0
		int blen = 0
		char* a = wexec_read_file_bytes(strv_get(argv, 1), &alen)
		char* b = wexec_read_file_bytes(strv_get(argv, 2), &blen)
		int status = 0
		if ((a == 0) || (b == 0)):
			string_append(out, c"cmp: cannot read input\n")
			status = 2
		else:
			int k = 0
			while ((k < alen) && (k < blen) && (a[k] == b[k])): k = k + 1
			if ((k < alen) && (k < blen)):
				string_append(out, strv_get(argv, 1))
				string_append_char(out, ' ')
				string_append(out, strv_get(argv, 2))
				string_append(out, c" differ: byte ")
				string_append_int(out, k + 1)
				string_append_char(out, 10)
				status = 1
			else if (alen != blen):
				string_append(out, c"cmp: EOF on ")
				if (alen < blen): string_append(out, strv_get(argv, 1))
				else: string_append(out, strv_get(argv, 2))
				string_append_char(out, 10)
				status = 1
		if (a != 0): free(a)
		if (b != 0): free(b)
		return wexec_builtin_result(status, out)
	string_free(out)
	return 0


int wexec_is_target_selector(char* arg):
	return wexec_selector_word(arg)


# Windows: manifest steps compile host tools with a bare 'bin/wv2 f.w -o
# bin/tool' (the default target is the 32-bit Linux ELF) and then run
# bin/tool -- the generator targets every run builds first, among
# others. The native target on Windows is win64, so such a compile gets
# the win64 selector and a '.exe' output name (a later 'bin/tool' step
# resolves to it through the .exe fallback). Compiles that name a
# target keep it, except that a win64 output also gains '.exe'. Returns
# argv itself when nothing changes, else a fresh vector (*count
# updated). Keep atomic_output aligned with any native '.exe' suffix.
char** wexec_windows_native_step(char** argv, int* count, char** atomic_output):
	char* program = strv_get(argv, 0)
	if ((strcmp(program, c"bin/wv2") != 0) && (strcmp(program, c"bin/wv2.exe") != 0)):
		return argv
	int n = *count
	int insert = 1
	if (n > 1):
		if (wexec_is_target_selector(strv_get(argv, 1))):
			insert = 0
			if (strcmp(strv_get(argv, 1), c"win64") != 0):
				return argv
	char** out = strv_new(n + insert)
	strv_set(out, 0, program)
	int j = 1
	if (insert):
		strv_set(out, 1, c"win64")
		j = 2
	for i in range(1, n):
		char* arg = strv_get(argv, i)
		if ((i > 1) && (strcmp(strv_get(argv, i - 1), c"-o") == 0) && (ends_with(arg, c".exe") == 0)):
			string_builder* exe = string_new()
			string_append(exe, arg)
			string_append(exe, c".exe")
			if ((*atomic_output != 0) && (strcmp(*atomic_output, arg) == 0)):
				*atomic_output = exe.data
			arg = exe.data
			free(exe)
		strv_set(out, j, arg)
		j = j + 1
	*count = n + insert
	return out


int wexec_index_of_char(char* s, int c):
	int i = 0
	while (s[i] != 0):
		if (s[i] == c):
			return i
		i = i + 1
	return -1


# A step's "env" (["NAME=value", ...], each overriding or adding one
# variable; "NAME=" sets it empty) and "cwd" (the child's working
# directory) replace the shell's "NAME=value cmd" and "cd dir && cmd"
# (issue #323: no shell). Returns 0 after reporting a malformed field.
spawn_options* wexec_step_spawn_options(char* target_name, int step_index, json_value* step):
	spawn_options* opts = spawn_options_new()
	json_value* cwd = json_object_get(step, c"cwd")
	if (cwd != 0):
		if (cwd.type != json_type_string()):
			wexec_step_error(target_name, step_index, c"\"cwd\" must be a string")
			free(opts)
			return 0
		opts.cwd = cwd.string_value
	json_value* env = json_object_get(step, c"env")
	if (env == 0):
		return opts
	if (env.type == json_type_string()):
		json_value* single = json_array()
		json_array_push(single, env)
		env = single
	if (env.type != json_type_array()):
		wexec_step_error(target_name, step_index, c"\"env\" must be a string or an array of \"NAME=value\" strings")
		free(opts)
		return 0
	char** envp = env_current()
	int i = 0
	while (i < json_array_length(env)):
		json_value* entry = json_array_get(env, i)
		int eq = -1
		if (entry.type == json_type_string()): eq = wexec_index_of_char(entry.string_value, '=')
		if (eq <= 0):
			wexec_step_error(target_name, step_index, c"\"env\" entries must be \"NAME=value\" strings")
			free(opts)
			return 0
		char* name = strclone(entry.string_value)
		name[eq] = 0
		envp = env_copy_with(envp, name, entry.string_value + eq + 1)
		i = i + 1
	opts.env = envp
	return opts


# With a step "cwd", argv[0] (a PATH hit or a repo-relative path such as
# bin/wtest) still names a file relative to where wexec runs, so it is
# made absolute before the child changes directory.
char* wexec_absolute_program(char* program):
	if ((program[0] == '/') || (wexec_index_of_char(program, '/') < 0)):
		return program
	char* buf = cast(char*, malloc(4096))
	if (getcwd(buf, 4096) < 0):
		free(buf)
		return program
	string_builder* s = string_new()
	string_append(s, buf)
	string_append_char(s, '/')
	string_append(s, program)
	free(buf)
	return s.data


# Resolve an output in the child's cwd, while publication runs in wexec.
char* wexec_step_output_path(json_value* step, char* path):
	char* cwd = jfield_string(step, c"cwd")
	if ((cwd == 0) || (path[0] == '/')): return strclone(path)
	if (os_windows()):
		if (path[0] == 92): return strclone(path)
		if ((strlen(path) > 1) && (path[1] == ':')): return strclone(path)
	return cstr(f"{cwd}/{path}")


# Replace exactly one output argument with a worker-private sibling path.
# The manifest (and thus its cache key) keeps the public output name.
int wexec_stage_output(char* target_name, int step_index, json_value* step, char** argv, int count, char* output, char** staged):
	json_value* value = json_object_get(step, c"atomic_output")
	if (value == 0): return 0
	if ((value.type != json_type_string()) || (value.string_value[0] == 0)):
		wexec_step_error(target_name, step_index, c"\"atomic_output\" must be a nonempty string")
		return 1
	int position = -1
	for i in range(1, count):
		if (strcmp(strv_get(argv, i), output) == 0):
			if (position >= 0):
				wexec_step_error(target_name, step_index, c"\"atomic_output\" must match exactly one command argument after argv[0]")
				return 1
			position = i
	if (position < 0):
		wexec_step_error(target_name, step_index, c"\"atomic_output\" must match exactly one command argument after argv[0]")
		return 1
	*staged = cstr(f"{output}.stage.{getpid()}.{step_index}")
	char* path = wexec_step_output_path(step, *staged)
	# A recycled pid must never reuse a partial file left by a killed run.
	unlink(path)
	free(path)
	strv_set(argv, position, *staged)
	return 0


int wexec_run_step(char* target_name, int step_index, json_value* step):
	if (step.type != json_type_object()):
		wexec_step_error(target_name, step_index, c"step is not a JSON object")
		return 1
	json_value* cmd = json_object_get(step, c"cmd")
	if (cmd == 0):
		wexec_step_error(target_name, step_index, c"step has no \"cmd\"")
		return 1
	if (cmd.type != json_type_array()):
		wexec_step_error(target_name, step_index, c"\"cmd\" is not an array")
		return 1
	int count = json_array_length(cmd)
	if (count < 1):
		wexec_step_error(target_name, step_index, c"\"cmd\" is empty")
		return 1
	json_value* sandbox = json_object_get(step, c"sandbox")
	if (sandbox != 0):
		int valid = sandbox.type == json_type_string()
		if (valid): valid = strcmp(sandbox.string_value, c"cell") == 0
		if (json_object_get(step, c"cwd") != 0 || json_object_get(step, c"env") != 0 || json_object_get(step, c"atomic_output") != 0): valid = 0
		if (valid == 0):
			wexec_step_error(target_name, step_index, c"sandbox must be cell; cwd, env and atomic_output are unsupported")
			return 1

	# The win64 self-host targets prefix their PE binaries with "wine" so
	# the one manifest works on Linux; on Windows the binaries run
	# natively, so a leading "wine" token is dropped.
	int skip = 0
	if (os_windows() && (count > 1)):
		json_value* first = json_array_get(cmd, 0)
		if (first.type == json_type_string()):
			if (strcmp(first.string_value, c"wine") == 0): skip = 1
	count = count - skip

	char** argv = strv_new(count)
	for i in range(count):
		json_value* piece = json_array_get(cmd, i + skip)
		if (piece.type != json_type_string()):
			wexec_step_error(target_name, step_index, c"\"cmd\" entries must be strings")
			free(cast(char*, argv))
			return 1
		strv_set(argv, i, piece.string_value)

	char* atomic_output = jfield_string(step, c"atomic_output")
	if (os_windows()):
		char** native = wexec_windows_native_step(argv, &count, &atomic_output)
		if (native != argv):
			free(cast(char*, argv))
			argv = native
	# Echo the stable manifest command, then redirect only the child's output.
	wexec_echo_command(argv, count)
	char* staged = 0
	if (wexec_stage_output(target_name, step_index, step, argv, count, atomic_output, &staged)):
		free(cast(char*, argv))
		return 1
	defer free(staged)
	char* staged_path = 0
	if (staged != 0): staged_path = wexec_step_output_path(step, staged)
	defer free(staged_path)
	char* program = wexec_resolve_program(strv_get(argv, 0))
	char* stdin_text = jfield_string(step, c"stdin")
	int timeout_ms = wexec_step_timeout_ms(step)
	spawn_options* opts = wexec_step_spawn_options(target_name, step_index, step)
	if (opts == 0):
		free(cast(char*, argv))
		return 1
	char* cwd = jfield_string(step, c"cwd")
	if (cwd != 0): program = wexec_absolute_program(program)
	process_result* result = 0
	if (sandbox != 0):
		int valid = 1
		char* socket_path = jfield_string(step, c"vm_socket")
		if (socket_path == 0): socket_path = env_get(c"WVM_SOCKET")
		int template_id = 0
		json_value* selected = json_object_get(step, c"vm_template")
		if (selected != 0):
			if (selected.type != json_type_int() || selected.int_value < 1): valid = 0
			else: template_id = selected.int_value
		if (json_object_get(step, c"timeout_ms") == 0 && timeout_ms > 600000): timeout_ms = 600000
		if (valid && socket_path != 0 && timeout_ms > 0 && timeout_ms <= 600000):
			char* image = wexec_absolute_program(program)
			strv_set(argv, 0, image)
			result = wvm_client_cell_run(socket_path, image, template_id, argv, stdin_text, timeout_ms)
			if (image != program): free(image)
		else: wexec_step_error(target_name, step_index, c"cell sandbox requires VM socket, valid template, and timeout_ms in 1..600000")
	else: result = process_run(program, argv, opts, stdin_text, timeout_ms)
	free(opts)
	if ((result == 0) && sandbox == 0 && os_windows()): result = wexec_windows_builtin(argv, count)
	free(cast(char*, argv))
	if (result == 0):
		if (staged_path != 0): unlink(staged_path)
		wexec_step_error(target_name, step_index, c"failed to spawn command")
		return 1

	# An expected failure that passes every check hides its captured
	# streams behind a one-line marker; everything else re-emits them
	# up front as before (and an expected failure that misses a check
	# re-emits them after the error, for debugging).
	int expects_failure = wexec_step_expects_failure(step)
	if (expects_failure == 0): wexec_emit_output(result)
	int failed = wexec_write_capture(target_name, step_index, step, c"stdout_file", result.stdout_text, result.stdout_length)
	if (failed == 0):
		failed = wexec_write_capture(target_name, step_index, step, c"stderr_file", result.stderr_text, result.stderr_length)
	if (failed == 0): failed = wexec_check_status(target_name, step_index, step, result, timeout_ms)
	if (failed == 0):
		failed = wexec_check_expectation(target_name, step_index, step, c"expect_stdout", c"stdout", result.stdout_text, 0)
	if (failed == 0):
		failed = wexec_check_expectation(target_name, step_index, step, c"expect_stderr", c"stderr", result.stderr_text, 0)
	if (failed == 0):
		failed = wexec_check_expectation(target_name, step_index, step, c"reject_stdout", c"stdout", result.stdout_text, 1)
	if (failed == 0):
		failed = wexec_check_expectation(target_name, step_index, step, c"reject_stderr", c"stderr", result.stderr_text, 1)
	if (expects_failure):
		if (failed): wexec_emit_output(result)
		else: wexec_note_expected_failure(result)
	if (staged_path != 0):
		# Expected failures must never publish their partial output, even if
		# their status/diagnostic assertions passed. Publish only after all
		# checks, so a failed step preserves the previous executable.
		if ((failed == 0) && (result.status == 0) && (expects_failure == 0)):
			char* output_path = wexec_step_output_path(step, atomic_output)
			if (rename(staged_path, output_path) < 0):
				wexec_step_error(target_name, step_index, cstr(f"cannot publish atomic output {output_path}"))
				failed = 1
			free(output_path)
		unlink(staged_path)
	process_result_free(result)
	return failed


/* The scheduler.

Targets run as concurrently forked copies of wexec itself: the child
redirects its stdout/stderr into pipes and runs the target's steps with
the ordinary sequential machinery, so everything a target prints stays
attributable to it. The parent polls every worker's pipes, buffers
output, and prints each target's output in start order (the oldest
in-flight worker streams live, later ones are held back until it
finishes), so parallel logs never interleave. Cache keys are computed
and stamps written by the parent only; a cache hit completes a target
without forking. The first failure stops new launches, in-flight
targets are drained, the epilogue counts the targets never attempted,
and the run exits 1 — make without -k. Under --keep-going (make -k)
a failure only marks its dependents broken: they are skipped, every
independent target still runs, and the epilogue names each failed and
skipped target before the run exits 1. */

# Depth-first closure collection: validates deps, diagnoses unknown
# targets and cycles, and appends every reachable target in dependency
# order (the serial execution order) to wexec_closure.
int wexec_collect_closure(char* name):
	int state = wexec_states.get(name, 0)
	if (state == 2): return 0
	if (state == 1):
		wexec_error2(c"dependency cycle involving target ", name)
		return 1
	json_value* target = wexec_targets.get(name, 0)
	if (target == 0):
		wexec_error2(c"unknown target ", name)
		return 1
	char* unavailable = jfield_string(target, c"host_unavailable")
	if (unavailable != 0):
		wexec_error2(name, cstr(f": {unavailable}"))
		return 1
	wexec_states[name] = 1
	json_value* deps = json_object_get(target, c"deps")
	if (deps != 0):
		if (deps.type != json_type_array()):
			wexec_error2(c"\"deps\" is not an array in target ", name)
			return 1
		int i = 0
		while (i < json_array_length(deps)):
			json_value* dep = json_array_get(deps, i)
			if (dep.type != json_type_string()):
				wexec_error2(c"\"deps\" entries must be strings in target ", name)
				return 1
			if (wexec_collect_closure(dep.string_value)): return 1
			i = i + 1
	wexec_states[name] = 2
	wexec_closure.push(name)
	return 0


/* Generated sources (issue #323). Files such as lib/grapheme_data.w
are build outputs, not committed: their generator targets join the
"generated" umbrella (through tag=generated), and every run builds that
umbrella before anything outside its own closure starts, so any compile
sees them. Its members declare inputs and outputs, so once they exist
this costs one cache check. Directory inputs skip those outputs when
hashing (they are a function of their generators' inputs), so a
freshly generated file does not change the key of a target such as
wv2 that lists lib/. */
int wexec_gen_holds(char* name):
	if (wexec_gen_gate == 0): return 0
	return wexec_gen_members.get(name, 0) == 0


void wexec_gen_load_outputs():
	if (wexec_gen_outputs_loaded): return
	wexec_gen_outputs_loaded = 1
	wexec_gen_outputs = new map[char*, int]
	json_value* umbrella = wexec_targets.get(c"generated", 0)
	if (umbrella == 0): return
	json_value* deps = jfield_array(umbrella, c"deps")
	if (deps == 0): return
	int i = 0
	while (i < json_array_length(deps)):
		json_value* dep = json_array_get(deps, i)
		json_value* member = 0
		if (dep.type == json_type_string()): member = wexec_targets.get(dep.string_value, 0)
		json_value* outputs = 0
		if (member != 0): outputs = json_object_get(member, c"outputs")
		if ((outputs != 0) && (outputs.type == json_type_array())):
			int j = 0
			while (j < json_array_length(outputs)):
				json_value* output = json_array_get(outputs, j)
				if (output.type == json_type_string()): wexec_gen_outputs[output.string_value] = 1
				j = j + 1
		i = i + 1


int wexec_is_generated_output(char* path):
	wexec_gen_load_outputs()
	return wexec_gen_outputs.get(path, 0)


int wexec_deps_finished(char* name):
	if (wexec_gen_holds(name) && (wexec_finished.get(c"generated", 0) == 0)): return 0
	json_value* target = wexec_targets.get(name, 0)
	json_value* deps = json_object_get(target, c"deps")
	if (deps == 0): return 1
	int i = 0
	while (i < json_array_length(deps)):
		json_value* dep = json_array_get(deps, i)
		if (wexec_finished.get(dep.string_value, 0) == 0): return 0
		i = i + 1
	return 1


# --keep-going: a target whose dependency failed (or was itself skipped
# behind a failure) can never build. Deps were validated as strings when
# the closure was collected.
int wexec_deps_broken(char* name):
	if (wexec_gen_holds(name) && wexec_broken.get(c"generated", 0)): return 1
	json_value* target = wexec_targets.get(name, 0)
	json_value* deps = json_object_get(target, c"deps")
	if (deps == 0): return 0
	int i = 0
	while (i < json_array_length(deps)):
		json_value* dep = json_array_get(deps, i)
		if (wexec_broken.get(dep.string_value, 0)): return 1
		i = i + 1
	return 0


void wexec_print_target_header(char* name, char* suffix):
	wstream* out = stdout_writer()
	stream_write_cstr(out, c"wexec: target ")
	stream_write_cstr(out, name)
	stream_write_line(out, suffix)
	stream_flush(out)


int wexec_run_steps(char* name, json_value* target):
	json_value* steps = json_object_get(target, c"steps")
	if (steps == 0): return 0
	if (steps.type != json_type_array()):
		wexec_error2(c"\"steps\" is not an array in target ", name)
		return 1
	int i = 0
	while (i < json_array_length(steps)):
		if (wexec_run_step(name, i, json_array_get(steps, i))): return 1
		i = i + 1
	return 0


struct wexec_worker:
	char* name
	char* key            # cache key to stamp on success, or 0
	int pid
	int stdout_fd        # -1 once EOF
	int stderr_fd
	process_capture* out_buffer
	process_capture* err_buffer
	int out_printed      # bytes already written through to our stdout
	int err_printed
	int done


void wexec_mark_finished(char* name, char* key):
	if (key != 0): wexec_cache_store(name, key)
	wexec_finished[name] = 1
	wexec_completed = wexec_completed + 1


/* Shared remote build cache (issue #251 Direction 3, D3-2): a dumb
content-addressed HTTP read-through cache layered on top of the local
bin/.wexec_cache stamp above. Every code path below is gated on
wexec_cache_url() (the W_CACHE_URL env var) being set, and the push
half additionally on W_CACHE_PUSH=1 (what CI sets; a plain developer
checkout only ever reads) -- with neither set, wexec_cache_url() is a
single cheap env_get() and nothing else here ever runs, so the
env-unset path is byte-for-byte the pre-existing local-cache-only
behavior. That invariant is the whole point: a cache outage, a wrong
URL, or the feature being off entirely must never be able to break a
build, only slow it back down to "as if this feature didn't exist".

Protocol: GET/PUT <W_CACHE_URL>/objects/<first 2 hex>/<remaining 62
hex>, keyed on the same SHA-256 hex wexec_cache_key already computes
for the target's local stamp -- the loose-object path layout
libs/extras/vcs/cas.w's on-disk store uses (cas_object_path), so a
server backed by that module (see tests/wexec_remote_cache_test.w's
fixture server) can serve GET/PUT with no translation between the wire
path and its own store layout. A GET miss is any non-200 response
(canonically 404); any transport-level failure (DNS, connect, timeout,
TLS, ...) is also just a miss, but the first one per process
additionally prints one "remote cache unreachable" warning to stderr
-- worth knowing about once, not worth a line per target. PUT
failures warn the same way and are otherwise ignored: a push is
best-effort, and the target already succeeded locally either way.

Only targets that declare a non-empty "outputs" array participate
(wexec_target_has_outputs): a run-only target (a test whose value is
the run itself, not a file) has nothing to serialize into a bundle or
restore a skip against, so it is never looked up or pushed.

Bundle format (the GET response / PUT request body): a small
length-prefixed archive of the target's declared "outputs" files,
binary safe throughout (paths and file bytes are copied by explicit
length, never NUL/strlen-scanned) --

  "WBUN1\n"              magic + format version
  "<count>\n"            decimal file count
  per file, in "outputs" order:
    "<path length>\n"
    <path length> bytes  the output path exactly as declared in the
                         manifest (e.g. "bin/wv2")
    "<content length>\n"
    <content length> bytes   the file's exact contents

Timeouts are short (wexec_cache_timeout_ms, a few seconds): a
misconfigured or dead cache must fail fast, not stall the build. */

char* wexec_cache_url_value
int wexec_cache_url_loaded
int wexec_remote_warned


# Memoized W_CACHE_URL (0 when unset or empty -- the "cache disabled"
# state every caller in this section checks first).
char* wexec_cache_url():
	if (wexec_cache_url_loaded == 0):
		wexec_cache_url_loaded = 1
		char* raw = env_get(c"W_CACHE_URL")
		if (raw != 0):
			if (raw[0] != 0): wexec_cache_url_value = raw
	return wexec_cache_url_value


int wexec_cache_push_enabled():
	char* raw = env_get(c"W_CACHE_PUSH")
	if (raw == 0): return 0
	return strcmp(raw, c"1") == 0


# One warning line per process, the first time the remote cache proves
# unreachable (a transport failure or a corrupt bundle -- not a plain
# 404 miss); silent after that.
void wexec_remote_warn(char* detail):
	if (wexec_remote_warned): return
	wexec_remote_warned = 1
	wstream* err = stderr_writer()
	stream_write_cstr(err, c"wexec: warning: remote cache unreachable (")
	stream_write_cstr(err, detail)
	stream_write_line(err, c"); building locally")
	stream_flush(err)


int wexec_target_has_outputs(json_value* target):
	json_value* outputs = jfield_array(target, c"outputs")
	if (outputs == 0): return 0
	return json_array_length(outputs) > 0


# "<base>/objects/<first 2 hex>/<remaining 62 hex>" -- cas.w's loose
# object path, built against a caller-supplied base URL (one trailing
# slash tolerated).
char* wexec_cache_object_url(char* base, char* key):
	string_builder* s = string_new()
	string_append(s, base)
	if (s.length > 0):
		if (s.data[s.length - 1] == '/'):
			s.length = s.length - 1
			s.data[s.length] = 0
	string_append(s, c"/objects/")
	string_append_char(s, key[0])
	string_append_char(s, key[1])
	string_append_char(s, '/')
	string_append(s, key + 2)
	char* url = s.data
	free(s)
	return url


# Exact-byte copy: length bytes at data+pos, NUL-terminated for
# convenience only. Never strlen/substring-based -- bundle payloads are
# arbitrary binary and may contain embedded NUL bytes.
char* wexec_bundle_slice(char* data, int pos, int length):
	char* out = cast(char*, malloc(length + 1))
	for i in range(length): out[i] = data[pos + i]
	out[length] = 0
	return out


int wexec_bundle_check_magic(char* data, int length, int* pos):
	char* magic = c"WBUN1\n"
	int n = strlen(magic)
	if ((length - *pos) < n): return 0
	for i in range(n):
		if (data[*pos + i] != magic[i]): return 0
	*pos = *pos + n
	return 1


# A decimal integer line ("<digits>\n"); advances *pos past the
# newline. Returns -1 on any framing error (no digits, no terminator,
# run off the end) instead of trusting a malformed/truncated bundle.
int wexec_bundle_read_uint(char* data, int length, int* pos):
	int p = *pos
	int value = 0
	int digits = 0
	while ((p < length) && (data[p] >= '0') && (data[p] <= '9')):
		value = value * 10 + (data[p] - '0')
		digits = digits + 1
		p = p + 1
	if ((digits == 0) || (p >= length) || (data[p] != 10)): return -1
	*pos = p + 1
	return value


# The bundle records no file modes, so a restored file is made
# executable when its content starts like a program: ELF, Mach-O, PE or
# a #! script -- what declared outputs such as bin/wv2 are.
int wexec_bundle_looks_executable(char* data, int length):
	if (length < 2): return 0
	int b0 = data[0] & 255
	int b1 = data[1] & 255
	if ((b0 == '#') && (b1 == '!')): return 1
	if ((b0 == 'M') && (b1 == 'Z')): return 1
	if (length < 4): return 0
	int b2 = data[2] & 255
	int b3 = data[3] & 255
	if ((b0 == 127) && (b1 == 'E') && (b2 == 'L') && (b3 == 'F')): return 1
	if (((b0 == 207) || (b0 == 206)) && (b1 == 250) && (b2 == 237) && (b3 == 254)): return 1
	return 0


int wexec_bundle_write_file(char* path, char* data, int length):
	# 420 = rw-r--r--, 493 = rwxr-xr-x
	int mode = 420
	if (wexec_bundle_looks_executable(data, length)): mode = 493
	# 577 = O_WRONLY | O_CREAT | O_TRUNC
	int fd = open(path, 577, mode)
	if (fd < 0): return 0
	int written = 0
	if (length > 0): written = write(fd, data, length)
	close(fd)
	# O_TRUNC keeps an existing file's mode; set the one chosen above.
	file_chmod(path, mode)
	return written >= length


# Unpacks a bundle onto disk, writing each entry straight to its
# declared output path. Returns 1 on a fully valid, fully written
# bundle; any framing error or write failure aborts and returns 0 --
# the caller treats that exactly like a cache miss and falls back to
# building the target locally (partial writes from an aborted unpack
# are harmless: the target's normal steps will overwrite them).
int wexec_bundle_unpack(char* data, int length):
	int pos = 0
	if (wexec_bundle_check_magic(data, length, &pos) == 0): return 0
	int count = wexec_bundle_read_uint(data, length, &pos)
	if (count < 0): return 0
	for i in range(count):
		int path_len = wexec_bundle_read_uint(data, length, &pos)
		if (path_len <= 0): return 0
		if ((pos + path_len) > length): return 0
		char* path = wexec_bundle_slice(data, pos, path_len)
		pos = pos + path_len
		int content_len = wexec_bundle_read_uint(data, length, &pos)
		if (content_len < 0):
			free(path)
			return 0
		if ((pos + content_len) > length):
			free(path)
			return 0
		int wrote_ok = wexec_bundle_write_file(path, data + pos, content_len)
		free(path)
		if (wrote_ok == 0): return 0
		pos = pos + content_len
	return 1


# Whole-file read that tracks the exact byte length (unlike
# lib.file's file_read_text, whose caller only gets a NUL-terminated
# char* -- an output file's bytes may contain embedded NULs).
char* wexec_read_file_bytes(char* path, int* out_len):
	wstream* in = stream_open_read(path)
	if (in == 0): return 0
	string_builder* contents = string_new()
	stream_read_all(in, contents)
	stream_close(in)
	*out_len = contents.length
	char* data = contents.data
	free(contents)
	return data


# Serializes a list of files into a bundle (see the format above), in
# list order. Returns 0 when any listed file cannot be read; an empty
# list is a valid zero-file bundle.
char* wexec_bundle_build_paths(list[char*] paths, int* out_len):
	list[char*] blobs = new list[char*]
	list[int] sizes = new list[int]
	for char* path in paths:
		int flen = 0
		char* data = wexec_read_file_bytes(path, &flen)
		if (data == 0):
			for char* blob in blobs: free(blob)
			return 0
		blobs.push(data)
		sizes.push(flen)
	string_builder* s = string_new()
	string_append(s, c"WBUN1\n")
	string_append_int(s, paths.length)
	string_append_char(s, 10)
	int i = 0
	while (i < paths.length):
		char* path = paths[i]
		string_append_int(s, strlen(path))
		string_append_char(s, 10)
		string_append(s, path)
		string_append_int(s, sizes[i])
		string_append_char(s, 10)
		string_append_bytes(s, blobs[i], sizes[i])
		free(blobs[i])
		i = i + 1
	*out_len = s.length
	char* text = s.data
	free(s)
	return text


# Appends a target's declared "outputs" to paths, skipping duplicates.
# Returns 0 when an entry is not a string.
int wexec_bundle_add_outputs(json_value* target, list[char*] paths, map[char*, int] seen):
	json_value* outputs = jfield_array(target, c"outputs")
	if (outputs == 0): return 1
	int i = 0
	while (i < json_array_length(outputs)):
		json_value* entry = json_array_get(outputs, i)
		if (entry.type != json_type_string()): return 0
		if ((entry.string_value in seen) == 0):
			seen[entry.string_value] = 1
			paths.push(entry.string_value)
		i = i + 1
	return 1


# Serializes a target's declared "outputs" into a bundle. Returns 0
# (nothing to push) when "outputs" is missing/empty or any listed file
# cannot be read -- a target that just ran should always have its
# outputs present, but a push is best-effort and never worth failing
# the build over.
char* wexec_bundle_build(json_value* target, int* out_len):
	list[char*] paths = new list[char*]
	if (wexec_bundle_add_outputs(target, paths, new map[char*, int]) == 0): return 0
	if (paths.length == 0): return 0
	return wexec_bundle_build_paths(paths, out_len)


# GET <url>/objects/<key>; on a 200 with a bundle that unpacks cleanly,
# the target's outputs now exist on disk exactly as if it had just
# run. Returns 1 on a restored hit, 0 for a miss (404, any other
# status, a transport failure, or a corrupt bundle) -- the caller
# always falls back to a normal local build on 0. The actual HTTP call
# is tools/__arch__/<arch>/wexec_remote_http.w's wexec_remote_http_get
# (see that file for why this indirection exists -- win64 support).
int wexec_cache_remote_fetch(char* url, char* key):
	char* full = wexec_cache_object_url(url, key)
	int status = 0
	char* body = 0
	int body_len = 0
	char* error = 0
	int ok = 0
	if (wexec_remote_http_get(full, wexec_cache_timeout_ms, &status, &body, &body_len, &error)):
		if (status == 200):
			ok = wexec_bundle_unpack(body, body_len)
			if (ok == 0): wexec_remote_warn(c"corrupt bundle")
		if (body != 0): free(body)
	else: wexec_remote_warn(error)
	free(full)
	return ok


# PUT <url>/objects/<key> with the target's bundle. Best-effort: any
# failure (nothing to read, transport, non-2xx) only warns (once) and
# never affects the target's already-successful local result. The
# actual HTTP call is wexec_remote_http_put (see wexec_cache_remote_fetch).
void wexec_cache_remote_push(char* url, char* key, json_value* target):
	int length = 0
	char* bundle = wexec_bundle_build(target, &length)
	if (bundle == 0): return
	char* full = wexec_cache_object_url(url, key)
	char* error = 0
	if (wexec_remote_http_put(full, bundle, length, wexec_cache_timeout_ms, &error) == 0):
		wexec_remote_warn(error)
	free(full)
	free(bundle)


# Attempted from wexec_launch right after a local cache miss: eligible
# (W_CACHE_URL set, target declares "outputs") and a successful GET
# completes the target exactly like a local cache hit, just under a
# different log suffix. Returns 1 when the target was completed this
# way (the caller returns immediately, same as a local hit); 0 means
# proceed to the normal fork-and-run path.
int wexec_cache_remote_try(char* name, char* key, json_value* target):
	char* url = wexec_cache_url()
	if (url == 0): return 0
	if (wexec_target_has_outputs(target) == 0): return 0
	if (wexec_cache_remote_fetch(url, key) == 0): return 0
	wexec_print_target_header(name, c" (remote cache)")
	wexec_cache_store(name, key)
	wexec_finished[name] = 1
	wexec_completed = wexec_completed + 1
	return 1


# Called after a worker target finishes successfully: pushes the
# target's bundle when W_CACHE_PUSH=1 (what CI sets). A no-op whenever
# push is off, the target isn't cacheable, or it declares no outputs --
# the common developer-checkout case, so this is a single flag check
# in the fast path.
void wexec_cache_remote_push_if_enabled(char* name, char* key):
	if (key == 0): return
	if (wexec_cache_push_enabled() == 0): return
	char* url = wexec_cache_url()
	if (url == 0): return
	json_value* target = wexec_targets.get(name, 0)
	if (target == 0): return
	if (wexec_target_has_outputs(target) == 0): return
	wexec_cache_remote_push(url, key, target)


# Fixed-slot bookkeeping of live worker pids for wexec_on_termination's
# sweep: plain word stores, so the async handler only ever reads a
# consistent 0 or a real pid.
void wexec_live_worker_add(int pid):
	int i = 0
	while (i < wexec_live_worker_cap):
		if (wexec_live_worker_pids[i] == 0):
			wexec_live_worker_pids[i] = pid
			return
		i = i + 1


void wexec_live_worker_remove(int pid):
	int i = 0
	while (i < wexec_live_worker_cap):
		if (wexec_live_worker_pids[i] == pid):
			wexec_live_worker_pids[i] = 0
			return
		i = i + 1


# 1 when wbuild.cmd's bootstrapped compiler bin\wv2.exe exists.
int wexec_windows_compiler_present():
	int fd = open(c"bin/wv2.exe", 0, 0)
	if (fd < 0): return 0
	close(fd)
	return 1


# Windows has no fork(): run the target's steps in this process, one
# target at a time (an effective -j1), with output going straight to our
# own stdout/stderr. Returns 0 on success, -1 on failure (wexec_execute
# then treats it like a spawn failure: fail-fast, or poison dependents
# under --keep-going).
int wexec_launch_inline(char* name, char* key, json_value* target):
	wexec_print_target_header(name, c"")
	int rc = wexec_run_steps(name, target)
	if (rc == 0):
		wexec_mark_finished(name, key)
		wexec_cache_remote_push_if_enabled(name, key)
		return 0
	if (wexec_keep_going == 0):
		string_builder* fail_line = string_new()
		string_append(fail_line, c"wexec: failed: ")
		string_append(fail_line, name)
		string_append(fail_line, c" (exit status ")
		string_append_int(fail_line, rc)
		string_append(fail_line, c")")
		wstream* fail_err = stderr_writer()
		stream_write_line(fail_err, fail_line.data)
		stream_flush(fail_err)
		wexec_fail_lines.push(fail_line.data)
	return -1


# Launch one target. Returns 0 when the target completed inline (cache
# hit or no steps), 1 when a worker was forked, -1 on spawn failure.
int wexec_launch(char* name, list[wexec_worker*] workers):
	json_value* target = wexec_targets.get(name, 0)
	char* key = wexec_cache_key(name, target)
	if (key != 0):
		wexec_keys[name] = key
		if (wexec_no_cache == 0):
			if (wexec_cache_fresh(name, key, target)):
				wexec_print_target_header(name, c" (cached)")
				wexec_finished[name] = 1
				wexec_completed = wexec_completed + 1
				if (wexec_timings_stream != 0): wexec_target_cache[name] = c"local"
				return 0
			if (wexec_cache_remote_try(name, key, target)):
				if (wexec_timings_stream != 0): wexec_target_cache[name] = c"remote"
				return 0
	json_value* steps = json_object_get(target, c"steps")
	if (steps == 0):
		# Aggregate target: nothing to fork.
		wexec_print_target_header(name, c"")
		wexec_mark_finished(name, key)
		return 0
	if (os_windows()):
		if ((strcmp(name, c"wv2") == 0) && wexec_windows_compiler_present()):
			# The "wv2" target runs the Linux seed ./w; on Windows
			# wbuild.cmd owns the compiler instead (bin\wv2.exe from the
			# w.exe seed), and manifest steps naming bin/wv2 resolve to it.
			wexec_print_target_header(name, c" (bin/wv2.exe, bootstrapped by wbuild.cmd)")
			wexec_mark_finished(name, 0)
			return 0
		return wexec_launch_inline(name, key, target)

	int out_read = -1
	int out_write = -1
	int err_read = -1
	int err_write = -1
	if (process_make_pipe(&out_read, &out_write) < 0):
		wexec_error2(c"cannot create pipes for target ", name)
		return -1
	if (process_make_pipe(&err_read, &err_write) < 0):
		close(out_read)
		close(out_write)
		wexec_error2(c"cannot create pipes for target ", name)
		return -1
	int pid = fork()
	if (pid < 0):
		close(out_read)
		close(out_write)
		close(err_read)
		close(err_write)
		wexec_error2(c"cannot fork worker for target ", name)
		return -1
	if (pid == 0):
		# Worker: everything we print belongs to this target.
		close(out_read)
		close(err_read)
		process_redirect(out_write, 1)
		process_redirect(err_write, 2)
		if (wexec_groups_active):
			# Lead a fresh process group so every step child (and its
			# children) is sweepable as one unit; the parent makes the
			# same setpgid call from its side of the fork (the shell
			# job-control idiom), whichever runs first wins. The
			# inherited live table is cleared so the termination
			# handler, delivered to this worker directly, can never
			# sweep sibling workers' groups -- and the inherited lock
			# ownership is dropped so no worker exit path can ever
			# unlink the parent's live bin/.wexec_lock.
			wexec_live_worker_cap = 0
			wexec_lock_held = 0
			if (wexec_process_group_enter() == 0): wexec_worker_group = 1
		wexec_print_target_header(name, c"")
		exit(wexec_run_steps(name, target))
	close(out_write)
	close(err_write)
	if (wexec_groups_active):
		wexec_process_group_assign(pid)
		wexec_live_worker_add(pid)

	wexec_worker* w = new wexec_worker()
	w.name = name
	w.key = key
	w.pid = pid
	w.stdout_fd = out_read
	w.stderr_fd = err_read
	w.out_buffer = new process_capture()
	w.err_buffer = new process_capture()
	process_capture_init(w.out_buffer)
	process_capture_init(w.err_buffer)
	w.out_printed = 0
	w.err_printed = 0
	w.done = 0
	workers.push(w)
	return 1


# Write through any buffered output the worker has not printed yet.
# Only the oldest unfinished worker streams live; the rest are flushed
# when they reach the head of the start-order queue.
void wexec_worker_flush(wexec_worker* w):
	if (w.out_buffer.length > w.out_printed):
		write(1, w.out_buffer.data + w.out_printed, w.out_buffer.length - w.out_printed)
		w.out_printed = w.out_buffer.length
	if (w.err_buffer.length > w.err_printed):
		write(2, w.err_buffer.data + w.err_printed, w.err_buffer.length - w.err_printed)
		w.err_printed = w.err_buffer.length


# --ordered-output: print a worker's whole captured stdout/stderr as one
# block, headed by a grep-friendly marker line, instead of the
# progressive start-order streaming wexec_worker_flush does. Called once
# per worker, right after it is reaped, so blocks come out in completion
# order and a target's own lines can never have another target's lines
# spliced between them: nothing else runs between these writes, since
# the scheduler is single-threaded.
void wexec_worker_emit_block(wexec_worker* w):
	wstream* out = stdout_writer()
	stream_write_cstr(out, c"wexec: --- ")
	stream_write_cstr(out, w.name)
	stream_write_line(out, c" ---")
	stream_flush(out)
	if (w.out_buffer.length > 0): write(1, w.out_buffer.data, w.out_buffer.length)
	if (w.err_buffer.length > 0): write(2, w.err_buffer.data, w.err_buffer.length)


# One read per poll wakeup; returns 1 when the pipe reached EOF.
int wexec_worker_drain(int fd, process_capture* buffer):
	return process_capture_read(buffer, fd) <= 0


# --keep-going epilogue: name every failed and skipped target, then the
# counts, so lost coverage is visible at the bottom of a long run.
void wexec_report_keep_going(int total):
	wstream* err = stderr_writer()
	for char* name in wexec_failed_list:
		stream_write_cstr(err, c"wexec: failed: ")
		stream_write_line(err, name)
	for char* name in wexec_skipped_list:
		stream_write_cstr(err, c"wexec: skipped: ")
		stream_write_cstr(err, name)
		stream_write_line(err, c" (dependency failed)")
	string_builder* s = string_new()
	string_append(s, c"wexec: keep-going: ")
	string_append_int(s, wexec_failed_list.length)
	string_append(s, c" failed, ")
	string_append_int(s, wexec_skipped_list.length)
	string_append(s, c" skipped, ")
	string_append_int(s, wexec_completed)
	string_append(s, c" succeeded (of ")
	string_append_int(s, total)
	string_append(s, c" targets)")
	stream_write_line(err, s.data)
	stream_flush(err)
	string_free(s)


# Fail-fast epilogue: repeat the "wexec: failed: <target> (exit status
# N)" line(s) printed at reap time, then say how much of the run was
# never attempted, so one broken target cannot silently cancel the rest
# of an umbrella run. The repeat matters under -j > 1: the reap-time
# line goes out before the held output of every younger worker is
# flushed, so in a long umbrella run it sits thousands of lines above
# the end of the log, where a CI log viewer (or an API that returns
# only the tail) never shows it. The count line stays silent when the
# failure was the last target scheduled.
void wexec_report_stopped_early(int total, int finished):
	wstream* err = stderr_writer()
	for char* line in wexec_fail_lines:
		stream_write_line(err, line)
	stream_flush(err)
	if (finished >= total): return
	string_builder* s = string_new()
	string_append(s, c"wexec: stopped early after failure: ")
	string_append_int(s, total - finished)
	string_append(s, c" of ")
	string_append_int(s, total)
	string_append(s, c" targets not attempted")
	stream_write_line(err, s.data)
	stream_flush(err)
	string_free(s)


void wexec_report_failures(int total, int finished):
	if (wexec_keep_going): wexec_report_keep_going(total)
	else: wexec_report_stopped_early(total, finished)


# Drive every requested target (and its dependency closure) to
# completion with up to wexec_jobs targets in flight. Returns 0 when
# everything succeeded.
int wexec_execute(list[char*] requested):
	for char* name in requested:
		json_value* target = wexec_targets.get(name, 0)
		if (target != 0 && json_object_has(target, c"host_skipped")):
			int skipped = jfield_int(target, c"host_skipped", 0)
			wstream* err = stderr_writer()
			char* suite_name = c"tests_darwin"
			if (build_host_android()): suite_name = c"tests_android"
			stream_write_line(err, cstr(f"wbuild: tests -> {suite_name}; {skipped} targets excluded (outside the qualified native suite; cross-platform coverage is not claimed)"))
			stream_flush(err)
	if (wexec_targets.get(c"generated", 0) != 0):
		if (wexec_collect_closure(c"generated")): return 1
		wexec_gen_members = new map[char*, int]
		for char* member in wexec_closure: wexec_gen_members[member] = 1
		wexec_gen_gate = 1
	for char* name in requested:
		if (wexec_collect_closure(name)): return 1
	# Before any cache key is computed: the rewrite is part of the
	# definition the key hashes (tools/wexec_debug_alloc.w).
	if (wexec_debug_alloc):
		if (wexec_debug_alloc_apply(wexec_closure, wexec_targets)): return 1
		if (wexec_debug_alloc == 2):
			list[char*] always = new list[char*]
			if (wexec_gen_gate):
				for char* member in wexec_gen_members: always.push(member)
			wexec_closure = wexec_debug_alloc_restrict(wexec_closure, wexec_targets, always)
		# The pass asked for every compiled program's closure. Keep
		# them now, so an interrupted run does not compute them again.
		if (deps_dirty): deps_cache_save()

	int total = wexec_closure.length
	list[wexec_worker*] workers = new list[wexec_worker*]
	int head = 0       # first worker whose output is not fully printed
	int running = 0
	int finished = 0
	int failed = 0
	char* poll_fds = cast(char*, malloc(2 * wexec_jobs * 8 + 16))

	while (finished < total):
		# Launch phase: start every ready target, oldest first. Inline
		# completions (cache hits, aggregates) can ready more targets,
		# so repeat until a full scan launches nothing.
		int launched_any = 1
		while (((failed == 0) || wexec_keep_going) && launched_any):
			launched_any = 0
			int t = 0
			while ((t < total) && (running < wexec_jobs)):
				char* name = wexec_closure[t]
				if (wexec_started.get(name, 0) == 0):
					if (wexec_keep_going && wexec_deps_broken(name)):
						# A dependency failed: this target can never
						# build. Record the skip and count it finished
						# so independent subgraphs keep the run alive.
						wexec_started[name] = 1
						wexec_broken[name] = 1
						wexec_skipped_list.push(name)
						wexec_timings_record(name, c"skipped")
						finished = finished + 1
						launched_any = 1
					else if (wexec_deps_finished(name)):
						wexec_started[name] = 1
						if (wexec_timings_stream != 0):
							wexec_target_timing_active[name] = 1
							wexec_target_started_ms[name] = process_monotonic_ms()
						int outcome = wexec_launch(name, workers)
						if (outcome < 0):
							wexec_timings_record(name, c"failed")
							failed = 1
							if (wexec_keep_going):
								# A spawn failure counts as the target
								# failing; dependents skip via broken.
								wexec_broken[name] = 1
								wexec_failed_list.push(name)
								finished = finished + 1
								launched_any = 1
						else if (outcome == 0):
							wexec_timings_record(name, c"passed")
							finished = finished + 1
							launched_any = 1
						else: running = running + 1
				t = t + 1

		if (running == 0):
			# Nothing in flight: done, or blocked behind a failure.
			if (finished < total): failed = 1
			if (failed):
				# Print whatever buffered output is left, in order.
				# --ordered-output already emitted every reaped worker's
				# block at reap time, so there is nothing left to flush.
				if (wexec_ordered_output == 0):
					while (head < workers.length):
						wexec_worker_flush(workers[head])
						head = head + 1
				free(poll_fds)
				wexec_report_failures(total, finished)
				return 1
			free(poll_fds)
			return 0

		# Collect the open pipe fds of every unfinished worker.
		int nfds = 0
		int i = head
		while (i < workers.length):
			wexec_worker* w = workers[i]
			if (w.done == 0):
				if (w.stdout_fd >= 0):
					process_pollfd_set(poll_fds, nfds, w.stdout_fd, 1)
					nfds = nfds + 1
				if (w.stderr_fd >= 0):
					process_pollfd_set(poll_fds, nfds, w.stderr_fd, 1)
					nfds = nfds + 1
			i = i + 1
		if (nfds > 0):
			# Bounded wait so reaps of pipe-less workers still happen.
			poll(cast(int*, poll_fds), nfds, 100)
		else: process_sleep_ms(2)

		# Drain readable pipes (walking the same fd order the poll set
		# was built in) and reap workers whose pipes have both closed.
		int slot = 0
		i = head
		while (i < workers.length):
			wexec_worker* w = workers[i]
			if (w.done == 0):
				if (w.stdout_fd >= 0):
					if (process_pollfd_revents(poll_fds, slot) != 0):
						if (wexec_worker_drain(w.stdout_fd, w.out_buffer)):
							close(w.stdout_fd)
							w.stdout_fd = -1
					slot = slot + 1
				if (w.stderr_fd >= 0):
					if (process_pollfd_revents(poll_fds, slot) != 0):
						if (wexec_worker_drain(w.stderr_fd, w.err_buffer)):
							close(w.stderr_fd)
							w.stderr_fd = -1
					slot = slot + 1
				if ((w.stdout_fd < 0) && (w.stderr_fd < 0)):
					int status = 0
					int reaped = wait4(w.pid, &status, 0, 0)
					if (wexec_groups_active):
						# Sweep the worker's whole process group: a
						# hung or backgrounded step descendant that
						# survived its own step (process_run only
						# SIGKILLs the direct child) dies here instead
						# of holding bin/ binaries open -- the ETXTBSY
						# "could not open output file" trap
						# (docs/projects/wexec.md, "Run-step timeouts
						# and child cleanup"). A pgid is not recycled
						# while any member survives, so the sweep
						# targets the right group or no group at all.
						wexec_live_worker_remove(w.pid)
						wexec_process_group_kill(w.pid)
					w.done = 1
					running = running - 1
					finished = finished + 1
					int decoded = process_decode_status(status)
					if (reaped < 0): decoded = 1
					if (decoded != 0):
						failed = 1
						if (wexec_keep_going):
							# Poison dependents so they are skipped
							# instead of waiting forever.
							wexec_broken[w.name] = 1
							wexec_failed_list.push(w.name)
						else:
							# Fail-fast: name the failing target at reap
							# time. The stopped-early epilogue is silent
							# when the failure is the last scheduled
							# target, and a worker killed mid-step takes
							# its captured step output with it, so
							# without this line such a run exits 1 with
							# an empty log.
							string_builder* fail_line = string_new()
							string_append(fail_line, c"wexec: failed: ")
							string_append(fail_line, w.name)
							string_append(fail_line, c" (exit status ")
							string_append_int(fail_line, decoded)
							string_append(fail_line, c")")
							wstream* fail_err = stderr_writer()
							stream_write_line(fail_err, fail_line.data)
							stream_flush(fail_err)
							wexec_fail_lines.push(fail_line.data)
					else:
						wexec_mark_finished(w.name, w.key)
						wexec_cache_remote_push_if_enabled(w.name, w.key)
					if (decoded == 0): wexec_timings_record(w.name, c"passed")
					else: wexec_timings_record(w.name, c"failed")
					if (wexec_ordered_output):
						# Print this worker's whole block now, in
						# completion order, instead of waiting for its
						# turn in the start-order queue below.
						wexec_worker_emit_block(w)
			i = i + 1

		# Print phase: stream the head worker live and retire every
		# finished worker at the front of the start-order queue.
		# --ordered-output already emitted every worker's block above,
		# atomically, at the moment it finished, so this queue-ordered
		# live-streaming path is skipped entirely under the flag.
		if (wexec_ordered_output == 0):
			while ((head < workers.length) && workers[head].done):
				wexec_worker_flush(workers[head])
				head = head + 1
			if (head < workers.length): wexec_worker_flush(workers[head])

	free(poll_fds)
	if (failed):
		wexec_report_failures(total, finished)
		return 1
	return 0


void wexec_make_dirs():
	json_value* dirs = jfield_array(wexec_manifest, c"dirs")
	if (dirs == 0): return
	int i = 0
	while (i < json_array_length(dirs)):
		json_value* dir = json_array_get(dirs, i)
		if (dir.type == json_type_string()):
			# Failure (usually EEXIST) is fine; a truly missing
			# directory surfaces when a step tries to use it.
			mkdir(dir.string_value, 493)
		i = i + 1


# tools/wbuildd.w's warm state: the default manifest (no -f), already
# generated and parsed by an earlier build the daemon served and kept
# until inotify reports a change that could alter it. Zero in a plain
# bin/wexec run.
json_value* wexec_warm_manifest
char* wexec_warm_manifest_label


# Generate the full registry, then apply host planning to the parsed
# manifest. Directory decoding is qualified on Linux, Windows and macOS.
int wexec_load_manifest(char* path):
	int repository = path == 0
	int scan_tree = wexec_dirents_supported() || os_windows()
	int warm = (path == 0) && (wexec_warm_manifest != 0)
	char* text = 0
	if (warm): manifest_source_label = wexec_warm_manifest_label
	else: text = manifest_source_text(path, scan_tree)
	if ((text == 0) && (warm == 0) && (path == 0) && scan_tree && (strcmp(manifest_source_label, c"build.base.json") == 0)):
		# A source-tree directive this binary's generator predates (the
		# tree grew new '# wbuild:' vocabulary since bin/wexec was
		# built) must not stop wbuild from rebuilding wexec itself, so
		# fall back to build.base.json's own targets, where wv2, wexec
		# and the rest of the toolchain live. Test targets are then
		# unknown, next to the generator's error printed above.
		wexec_error(c"manifest generation failed; loading build.base.json's targets only")
		text = manifest_source_text(path, 0)
	path = manifest_source_label
	manifest* m = 0
	if (warm): m = manifest_from_json(wexec_warm_manifest, path, 1)
	else:
		if (text == 0):
			if (strcmp(path, c"build.base.json") == 0):
				wexec_error(c"cannot generate the manifest from build.base.json")
			else: wexec_error2(c"cannot read manifest ", path)
			return 1
		m = manifest_parse(text, path, 1)
		free(text)
	if (m == 0):
		wexec_error(manifest_parse_error)
		return 1
	# --remote ships the logical manifest: the host's Mac/Android
	# planning would only mark Linux targets unavailable here.
	if (wexec_remote_host == 0): manifest_host_prepare(m, repository && strcmp(path, c"build.base.json") == 0)
	wexec_manifest = m.root
	wexec_targets = m.by_name
	wexec_names = m.names
	free(m)
	wexec_states = new map[char*, int]
	wexec_keys = new map[char*, char*]
	wexec_started = new map[char*, int]
	wexec_finished = new map[char*, int]
	wexec_closure = new list[char*]
	wexec_broken = new map[char*, int]
	wexec_failed_list = new list[char*]
	wexec_fail_lines = new list[char*]
	wexec_skipped_list = new list[char*]
	wexec_make_dirs()
	return 0


void wexec_list_targets():
	wstream* out = stdout_writer()
	for char* name in wexec_names: stream_write_line(out, name)
	stream_flush(out)


/* --list --json (docs/projects/ai_tooling_next_steps.md, "Test
selection" bullet 3): one NDJSON object per target with structural
facts, matching the {"field": value, ...}\n style compiler --json
output already uses (compiler/diagnostics.w's diag_emit). Plain --list
above is untouched; this is a separate code path selected by --json. */

int wexec_json_hex_digit(int value):
	if (value < 10): return '0' + value
	return 'a' + value - 10


void wexec_json_append_string(string_builder* s, char* text):
	string_append_char(s, '"')
	int i = 0
	while (text[i] != 0):
		int ch = text[i] & 255
		if (ch == '"'): string_append(s, c"\\\"")
		else if (ch == 92): string_append(s, c"\\\\")
		else if (ch == 10): string_append(s, c"\\n")
		else if (ch == 13): string_append(s, c"\\r")
		else if (ch == 9): string_append(s, c"\\t")
		else if (ch < 32):
			string_append(s, c"\\u00")
			string_append_char(s, wexec_json_hex_digit(ch >> 4))
			string_append_char(s, wexec_json_hex_digit(ch & 15))
		else: string_append_char(s, ch)
		i = i + 1
	string_append_char(s, '"')


void wexec_json_append_string_array(string_builder* s, list[char*] values):
	string_append_char(s, '[')
	int i = 0
	while (i < values.length):
		if (i > 0): string_append(s, c", ")
		wexec_json_append_string(s, values[i])
		i = i + 1
	string_append_char(s, ']')


void wexec_json_field_string_array(string_builder* s, char* name, list[char*] values):
	wexec_json_append_string(s, name)
	string_append(s, c": ")
	wexec_json_append_string_array(s, values)


void wexec_json_field_int(string_builder* s, char* name, int value):
	wexec_json_append_string(s, name)
	string_append(s, c": ")
	string_append_int(s, value)


void wexec_json_field_bool(string_builder* s, char* name, int value):
	wexec_json_append_string(s, name)
	string_append(s, c": ")
	if (value): string_append(s, c"true")
	else: string_append(s, c"false")


map[char*, int] wexec_generate_exclude_set
int wexec_generate_exclude_loaded


# "generate.exclude" (build.base.json) lists source paths wbuildgen
# should not auto-generate a target for; it is stripped from the
# generated build.json (tools/wbuildgen.w), so this is only ever
# non-empty when the manifest handed to wexec still carries it (e.g.
# -f build.base.json, or a fixture manifest built to exercise this).
void wexec_load_generate_exclude():
	if (wexec_generate_exclude_loaded): return
	wexec_generate_exclude_loaded = 1
	wexec_generate_exclude_set = new map[char*, int]
	json_value* generate = json_object_get(wexec_manifest, c"generate")
	if (generate == 0): return
	if (generate.type != json_type_object()): return
	json_value* exclude = jfield_array(generate, c"exclude")
	if (exclude == 0): return
	int i = 0
	while (i < json_array_length(exclude)):
		json_value* entry = json_array_get(exclude, i)
		if (entry.type == json_type_string()): wexec_generate_exclude_set[entry.string_value] = 1
		i = i + 1


int wexec_roots_in_generate_exclude(list[char*] roots):
	wexec_load_generate_exclude()
	for char* root in roots:
		if (wexec_generate_exclude_set.get(root, 0)): return 1
	return 0


int wexec_step_shells_out(json_value* step):
	json_value* cmd = jfield_array(step, c"cmd")
	if (cmd == 0): return 0
	if (json_array_length(cmd) < 1): return 0
	json_value* first = json_array_get(cmd, 0)
	if (first.type != json_type_string()): return 0
	if (strcmp(first.string_value, c"sh") == 0): return 1
	if (strcmp(first.string_value, c"bash") == 0): return 1
	return 0


# True when any step's argv[0] is a shell ("sh"/"bash") running an
# inline "-c" script or a shell script file, rather than a direct
# binary; those steps have no argv-visible relationship to the files
# they actually touch, unlike a plain "bin/wv2 root.w -o out" step.
int wexec_target_shells_out(json_value* target):
	json_value* steps = jfield_array(target, c"steps")
	if (steps == 0): return 0
	int i = 0
	while (i < json_array_length(steps)):
		json_value* step = json_array_get(steps, i)
		if (step.type == json_type_object()):
			if (wexec_step_shells_out(step)): return 1
		i = i + 1
	return 0


void wexec_list_json_one(wstream* out, char* name):
	json_value* target = wexec_targets.get(name, 0)

	json_value* steps = json_object_get(target, c"steps")
	int step_count = 0
	if (steps != 0):
		if (steps.type == json_type_array()): step_count = json_array_length(steps)

	list[char*] deps = new list[char*]
	json_value* deps_value = jfield_array(target, c"deps")
	if (deps_value != 0):
		int i = 0
		while (i < json_array_length(deps_value)):
			json_value* dep = json_array_get(deps_value, i)
			if (dep.type == json_type_string()): deps.push(dep.string_value)
			i = i + 1

	list[char*] archs = new list[char*]
	list[char*] roots = new list[char*]
	wexec_deps_collect_roots(target, archs, roots)
	list[char*] compile_roots = new list[char*]
	int r = 0
	while (r < roots.length):
		char* tagged = roots[r]
		if (strcmp(archs[r], c"x86") != 0):
			# Same "<arch> <root>" spelling deps_id uses for
			# bin/.wexec_deps_cache records, so a reader can cross-reference.
			tagged = deps_id(archs[r], roots[r])
		compile_roots.push(tagged)
		r = r + 1

	string_builder* line = string_new()
	string_append_char(line, '{')
	wexec_json_append_string(line, c"name")
	string_append(line, c": ")
	wexec_json_append_string(line, name)
	string_append(line, c", ")
	wexec_json_field_int(line, c"step_count", step_count)
	string_append(line, c", ")
	wexec_json_field_string_array(line, c"deps", deps)
	string_append(line, c", ")
	wexec_json_field_string_array(line, c"compile_roots", compile_roots)
	string_append(line, c", ")
	wexec_json_field_bool(line, c"shells_out", wexec_target_shells_out(target))
	string_append(line, c", ")
	wexec_json_field_bool(line, c"generate_exclude", wexec_roots_in_generate_exclude(roots))
	string_append_char(line, '}')
	stream_write_line(out, line.data)
	string_free(line)


void wexec_list_targets_json():
	wstream* out = stdout_writer()
	for char* name in wexec_names: wexec_list_json_one(out, name)
	stream_flush(out)


void wexec_report_ok():
	string_builder* s = string_new()
	string_append(s, c"wexec: OK (")
	string_append_int(s, wexec_completed)
	string_append(s, c" targets)")
	wstream* out = stdout_writer()
	stream_write_line(out, s.data)
	stream_flush(out)
	string_free(s)


# A shard owns runnable roots, not their prerequisites. Flatten only
# step-less umbrellas; preserving a runnable root's complete dependency
# closure deliberately allows shared prerequisites to repeat on runners.
int wexec_parse_shard(char* text):
	int part = 0
	int value = 0
	int digits = 0
	int i = 0
	while (text[i] != 0):
		int ch = text[i]
		if (ch == '/' && part == 0 && digits):
			wexec_shard_index = value
			part = 1
			value = 0
			digits = 0
		else if (ch >= '0' && ch <= '9'):
			# Bound before multiplication, including on 32-bit hosts.
			if (value > 100000): return 0
			value = value * 10 + ch - '0'
			digits = digits + 1
		else: return 0
		i = i + 1
	if (part != 1 || digits == 0 || value < 1 || wexec_shard_index >= value): return 0
	wexec_shard_count = value
	return 1


void wexec_shard_roots(char* name, map[char*, int] seen, list[char*] roots):
	if (seen.get(name, 0)): return
	seen[name] = 1
	json_value* target = wexec_targets.get(name, 0)
	json_value* steps = jfield_array(target, c"steps")
	if (steps != 0 && json_array_length(steps) > 0):
		roots.push(name)
		return
	json_value* deps = jfield_array(target, c"deps")
	if (deps == 0): return
	for i in range(json_array_length(deps)):
		wexec_shard_roots(json_array_get(deps, i).string_value, seen, roots)


# Accept the timing output directly, including concatenated shard files.
# Cache hits/skips are not representative execution costs. For duplicate
# targets retain the maximum observed uncached successful duration.
int wexec_load_shard_costs():
	wexec_shard_costs = new map[char*, int]
	list[char*] lines = file_read_lines(wexec_shard_costs_path)
	if (lines == 0):
		wexec_error2(c"cannot read shard costs ", wexec_shard_costs_path)
		return 0
	for char* line in lines:
		if (line[0] != 0):
			json_value* row = json_parse(line)
			if (row == 0 || row.type != json_type_object()):
				wexec_error(c"shard costs must be timing NDJSON objects")
				return 0
			char* name = jfield_string(row, c"target")
			char* status = jfield_string(row, c"status")
			char* cache = jfield_string(row, c"cache")
			int ms = jfield_int(row, c"elapsed_ms", 0)
			if (name != 0 && status != 0 && cache != 0):
				if (strcmp(status, c"passed") == 0 && strcmp(cache, c"none") == 0 && ms > 0):
					# Keep totals comfortably in a 32-bit word.
					if (ms > 86400000): ms = 86400000
					if (ms > wexec_shard_costs.get(name, 0)): wexec_shard_costs[strclone(name)] = ms
			json_free(row)
		free(line)
	return 1


int wexec_shard_weight(char* name):
	# A new target gets a conservative one-second estimate; after one
	# run its measured duration replaces this fallback automatically.
	return wexec_shard_costs.get(name, 1000)


list[char*] wexec_weighted_shard(list[char*] roots):
	# Descending duration, preserving lexical order on ties. Every root
	# is assigned exactly once to the lightest shard (index breaks ties).
	for i in range(1, roots.length):
		char* name = roots[i]
		int j = i - 1
		while (j >= 0 && wexec_shard_weight(roots[j]) < wexec_shard_weight(name)):
			roots[j + 1] = roots[j]
			j = j - 1
		roots[j + 1] = name
	list[int] loads = new list[int]
	for i in range(wexec_shard_count): loads.push(0)
	list[char*] selected = new list[char*]
	for char* name in roots:
		int shard = 0
		for i in range(1, loads.length):
			if (loads[i] < loads[shard]): shard = i
		int weight = wexec_shard_weight(name)
		if (loads[shard] > 2000000000 - weight):
			wexec_error(c"shard costs exceed supported total duration")
			return 0
		loads[shard] = loads[shard] + weight
		if (shard == wexec_shard_index): selected.push(name)
	wexec_sort_strings(selected)
	return selected


list[char*] wexec_select_shard(list[char*] requested):
	# Validate the entire requested graph before splitting, including
	# cycles/missing dependencies that would otherwise hide on a shard.
	for char* name in requested:
		if (wexec_collect_closure(name)): return 0
	for char* name in wexec_closure:
		json_value* steps = json_object_get(wexec_targets.get(name, 0), c"steps")
		if (steps != 0 && steps.type != json_type_array()):
			wexec_error2(c"\"steps\" is not an array in target ", name)
			return 0
	wexec_states = new map[char*, int]
	wexec_closure = new list[char*]
	map[char*, int] seen = new map[char*, int]
	list[char*] roots = new list[char*]
	for char* name in requested: wexec_shard_roots(name, seen, roots)
	wexec_sort_strings(roots)
	list[char*] selected = new list[char*]
	if (wexec_shard_costs_path != 0):
		if (wexec_load_shard_costs() == 0): return 0
		selected = wexec_weighted_shard(roots)
		if (selected == 0): return 0
	else:
		for i in range(roots.length):
			if (i % wexec_shard_count == wexec_shard_index): selected.push(roots[i])
	wstream* err = stderr_writer()
	stream_write_line(err, cstr(f"wexec: shard {wexec_shard_index}/{wexec_shard_count}: {selected.length} of {roots.length} runnable roots (shared dependencies retained)"))
	stream_flush(err)
	return selected


int wexec_timings_open(char* path):
	wexec_timings_stream = stream_open_write(path)
	if (wexec_timings_stream == 0):
		wexec_error2(c"cannot open timings file ", path)
		return 0
	wexec_target_timing_active = new map[char*, int]
	wexec_target_started_ms = new map[char*, int]
	wexec_target_elapsed_ms = new map[char*, int]
	wexec_target_status = new map[char*, char*]
	wexec_target_cache = new map[char*, char*]
	wexec_timings_started_ms = process_monotonic_ms()
	return 1


void wexec_timings_record(char* name, char* status):
	if (wexec_timings_stream == 0): return
	int elapsed = 0
	if (wexec_target_timing_active.get(name, 0)):
		elapsed = process_monotonic_ms() - wexec_target_started_ms[name]
	wexec_target_elapsed_ms[name] = elapsed
	wexec_target_status[name] = status
	string_builder* line = string_new()
	string_append(line, c"{\"type\":\"target\",\"target\":")
	wexec_json_append_string(line, name)
	string_append(line, c",\"elapsed_ms\":")
	string_append_int(line, elapsed)
	string_append(line, c",\"status\":")
	wexec_json_append_string(line, status)
	string_append(line, c",\"cache\":")
	wexec_json_append_string(line, wexec_target_cache.get(name, c"none"))
	string_append(line, c"}")
	stream_write_line(wexec_timings_stream, line.data)
	stream_flush(wexec_timings_stream)
	string_free(line)


int wexec_timings_finish(int failed):
	if (wexec_timings_stream == 0): return 0
	for char* name in wexec_closure:
		if (wexec_target_status.get(name, 0) == 0): wexec_timings_record(name, c"not_started")
	int elapsed = process_monotonic_ms() - wexec_timings_started_ms
	int total = wexec_closure.length
	stream_write_line(wexec_timings_stream, cstr(f"{{\"type\":\"summary\",\"elapsed_ms\":{elapsed},\"failed\":{failed},\"targets\":{total}}}"))
	stream_flush(wexec_timings_stream)
	wexec_timings_error = stream_error(wexec_timings_stream) != IO_OK
	io_result closed
	if (stream_close_checked(wexec_timings_stream, &closed) != IO_OK): wexec_timings_error = 1
	wexec_timings_stream = 0
	wstream* err = stderr_writer()
	stream_write_line(err, cstr(f"wexec: elapsed {elapsed} ms; slowest targets:"))
	map[char*, int] printed = new map[char*, int]
	int rank = 0
	while (rank < 10):
		char* slowest = 0
		int slow_ms = -1
		for char* name in wexec_closure:
			if (printed.get(name, 0) == 0 && wexec_target_timing_active.get(name, 0)):
				int target_ms = wexec_target_elapsed_ms.get(name, 0)
				if (target_ms > slow_ms):
					slowest = name
					slow_ms = target_ms
		if (slowest == 0): break
		printed[slowest] = 1
		char* status = wexec_target_status.get(slowest, c"unknown")
		char* cache = wexec_target_cache.get(slowest, c"none")
		stream_write_line(err, cstr(f"wexec:   {slow_ms} ms {slowest} ({status}, cache={cache})"))
		rank = rank + 1
	stream_flush(err)
	if (wexec_timings_error): wexec_error(c"cannot write timings file")
	return wexec_timings_error


# Default parallelism: one target per online CPU.
int wexec_default_jobs():
	char* text = file_read_text(c"/proc/cpuinfo")
	if (text == 0): return 1
	int count = 0
	int line_start = 1
	int i = 0
	while (text[i] != 0):
		if (line_start):
			if (starts_with(text + i, c"processor")): count = count + 1
		line_start = text[i] == 10
		i = i + 1
	free(text)
	if (count < 1): return 1
	return count


/* --trace <target> (issue #251 Direction 2, tools/wexec_trace.w): builds
the "declared" input set a traced target's reads are checked against,
mirroring exactly what wexec_cache_key already treats as this target's
cache-relevant inputs -- explicit "inputs" (files, and every file under
a directory prefix) plus, when bin/wv2 exists, the deps-driven
compile-root closures wexec_deps_collect_roots/wexec_deps_lookup compute
for caching. Dependency targets' own inputs are not folded in (a
dependency's cache key is opaque here just as it is in wexec_cache_key);
only this target's own declared inputs and its own steps' compile
roots count. */

# Splits a deps-closure blob (deps_blob's newline-guarded format) into
# individual file paths, adding each to `set`. Cloned since the blob's own storage is reused/rewritten
# elsewhere (bin/.wexec_deps_cache saves), unlike the "inputs" strings
# below, which point straight into the parsed manifest and outlive this
# call already.
void wexec_trace_add_blob_lines(map[char*, int] dest, char* blob):
	if (blob == 0): return
	string_builder* line = string_new()
	int j = 0
	while (blob[j] != 0):
		if (blob[j] == 10):
			if (line.length > 0): dest[strclone(line.data)] = 1
			string_clear(line)
		else: string_append_char(line, blob[j])
		j = j + 1
	string_free(line)


map[char*, int] wexec_trace_collect_declared(json_value* target):
	map[char*, int] declared = new map[char*, int]
	json_value* inputs = jfield_array(target, c"inputs")
	if (inputs != 0):
		int i = 0
		while (i < json_array_length(inputs)):
			json_value* entry = json_array_get(inputs, i)
			if (entry.type == json_type_string()):
				char* path = entry.string_value
				int n = strlen(path)
				if ((n > 0) && (path[n - 1] == '/')):
					char* dir = strclone(path)
					dir[n - 1] = 0
					list[char*] walked = new list[char*]
					wexec_collect_dir(dir, walked)
					for char* found in walked: declared[found] = 1
					free(dir)
				else: declared[path] = 1
			i = i + 1
	if (wexec_deps_usable()):
		list[char*] archs = new list[char*]
		list[char*] roots = new list[char*]
		wexec_deps_collect_roots(target, archs, roots)
		int r = 0
		while (r < roots.length):
			declared[roots[r]] = 1
			deps_entry* entry = wexec_deps_lookup(archs[r], roots[r])
			if ((entry.failed == 0) && (entry.blob != 0)):
				wexec_trace_add_blob_lines(declared, entry.blob)
			r = r + 1
	return declared


int wexec_trace_cmd(char* name, int hermetic):
	json_value* target = wexec_targets.get(name, 0)
	if (target == 0):
		wexec_error2(c"unknown target ", name)
		return 1
	map[char*, int] declared = wexec_trace_collect_declared(target)
	return wexec_trace_run(name, target, declared, hermetic)


/* Remote execution (issue #487): 'wexec --remote=<host> target...'
runs the requested targets on another machine over ssh -- the Mac
checkout's "ssh host w" habit (CLAUDE.md) made a build-system feature.
There is no execution API and no worker daemon: wexec ships the
targets' declared input closure to the host, runs them there with the
host's own ./wbuild, and brings the declared outputs back as a WBUN1
bundle (the shared-cache format above), so a remote result fills the
local stamp and, with W_CACHE_PUSH=1, the W_CACHE_URL cache exactly as
a local run would.

What is shipped is the set --trace --hermetic audits against
(wexec_trace_collect_declared): every closure target's declared
"inputs" (directory prefixes walked) plus its compile roots' import
closures, together with wbuild and SEEDS for the remote bootstrap and
the closures of "wv2", "wexec" and "generated", which wbuild and the
generated-source gate always run. Declared outputs of closure targets
and generated sources are left out: the host rebuilds them. The
manifest itself is shipped as .wexec_remote/manifest.json and loaded
there with -f, so the host runs the exact targets this checkout
generated; it is the logical (Linux) manifest, without this host's
Mac/Android planning, because the point of a remote is a platform this
host cannot run.

Upload is content addressed. Round 1 sends the index -- one
"<sha256> <mode> <path>" line per file -- and the host answers with
the hashes its object store lacks; round 2 sends a tar of just those
objects (objects/<sha256>, written by wexec_remote_tar_add below, so
nothing local needs tar) and runs the build; round 3 fetches the
bundle. A repeat run uploads only what changed. On the host, under
--remote-dir (default .cache/wexec-remote/w, relative to the remote
home):

  objects/<sha256>   every file content ever shipped
  base/              the shipped tree, updated from the index diff
  run/               a fresh copy of base/ per run, plus the previous
                     run's bin/ (its stamps and outputs are the host's
                     cache) and its ./w seed

Because run/ is rebuilt from base/ each time, a step sees exactly the
declared files: an undeclared read that works locally fails remotely.
That is the hermeticity the issue asks for, and 'wexec --trace <target>
--hermetic' on a Linux checkout names the undeclared file. Only bin/
carries over, as it does locally. One run per remote dir at a time.

The remote command is POSIX sh on the host (mkdir, cat, sort, comm, cp,
tar), wrapped in 'sh -c' so a non-POSIX login shell still works. The
transport is 'ssh <host> <command>'; WEXEC_REMOTE_SSH names another
program with the same calling convention (the test's local stand-in,
tests/wexec/fake_ssh.sh). ssh's own configuration (~/.ssh/config)
supplies ports, users and keys. */

char* wexec_remote_dir():
	if (wexec_remote_dir_arg != 0): return wexec_remote_dir_arg
	return c".cache/wexec-remote/w"


char* wexec_remote_manifest_path():
	return c".wexec_remote/manifest.json"


# Single-quotes text for sh: ' becomes '\''.
void wexec_remote_append_quoted(string_builder* s, char* text):
	string_append_char(s, 39)
	int i = 0
	while (text[i] != 0):
		if (text[i] == 39):
			string_append_char(s, 39)
			string_append_char(s, 92)
			string_append_char(s, 39)
			string_append_char(s, 39)
		else: string_append_char(s, text[i])
		i = i + 1
	string_append_char(s, 39)


# A relative path with no ".." component and no newline: anything else
# cannot be placed in the remote tree (and an index line is one line).
int wexec_remote_shippable_path(char* path):
	if ((path[0] == 0) || (path[0] == '/')): return 0
	int start = 0
	int i = 0
	while (1):
		char c = path[i]
		if ((c == 10) || (c == 13)): return 0
		if ((c == '/') || (c == 0)):
			if (((i - start) == 2) && (path[start] == '.') && (path[start + 1] == '.')): return 0
			if (c == 0): return 1
			start = i + 1
		i = i + 1
	return 1


struct wexec_remote_file:
	char* path
	char* hash
	int executable
	char* data      # in-memory content (the manifest), 0 = read path
	int length


char* wexec_remote_hash_bytes(char* data, int length):
	deps_hash h
	deps_hash_init(&h, 1)
	deps_hash_bytes(&h, data, length)
	return deps_hash_hex(&h)


# The closure to ship and key: the requested targets plus the targets
# wbuild and the generated-source gate always run on the host.
int wexec_remote_collect_closure(list[char*] requested):
	if (wexec_targets.get(c"generated", 0) != 0):
		if (wexec_collect_closure(c"generated")): return 1
	if (wexec_targets.get(c"wv2", 0) != 0):
		if (wexec_collect_closure(c"wv2")): return 1
	if (wexec_targets.get(c"wexec", 0) != 0):
		if (wexec_collect_closure(c"wexec")): return 1
	for char* name in requested:
		if (wexec_collect_closure(name)): return 1
	return 0


list[char*] wexec_remote_collect_paths():
	map[char*, int] produced = new map[char*, int]
	for char* name in wexec_closure:
		json_value* outputs = jfield_array(wexec_targets[name], c"outputs")
		if (outputs == 0): continue
		int i = 0
		while (i < json_array_length(outputs)):
			json_value* output = json_array_get(outputs, i)
			if (output.type == json_type_string()): produced[output.string_value] = 1
			i = i + 1
	map[char*, int] wanted = new map[char*, int]
	wanted[c"wbuild"] = 1
	wanted[c"SEEDS"] = 1
	for char* name in wexec_closure:
		map[char*, int] declared = wexec_trace_collect_declared(wexec_targets[name])
		for char* path, int present in declared: wanted[path] = present
	list[char*] paths = new list[char*]
	for char* path, int present in wanted:
		if (path in produced): continue
		if (wexec_is_generated_output(path)): continue
		if (wexec_remote_shippable_path(path) == 0): continue
		file_stat st
		if (file_stat_path(path, &st) < 0): continue
		if (file_is_reg(&st) == 0): continue
		paths.push(path)
	wexec_sort_strings(paths)
	return paths


# The logical manifest, as loaded (host planning is skipped under
# --remote), with any direct-file target synthesized this run.
char* wexec_remote_manifest_text():
	json_value* root = json_object()
	json_value* dirs = json_object_get(wexec_manifest, c"dirs")
	if (dirs != 0): json_object_set(root, c"dirs", dirs)
	json_value* targets = json_array()
	for char* name in wexec_names: json_array_push(targets, wexec_targets[name])
	json_object_set(root, c"targets", targets)
	return json_stringify(root)


list[wexec_remote_file*] wexec_remote_index_files(list[char*] paths):
	list[wexec_remote_file*] files = new list[wexec_remote_file*]
	for char* path in paths:
		int length = 0
		char* data = wexec_read_file_bytes(path, &length)
		if (data == 0): continue
		wexec_remote_file* f = new wexec_remote_file()
		f.path = path
		f.hash = wexec_remote_hash_bytes(data, length)
		free(data)
		file_stat st
		if (file_stat_path(path, &st) == 0): f.executable = (file_mode_perm(&st) & 64) != 0
		files.push(f)
	wexec_remote_file* m = new wexec_remote_file()
	m.path = wexec_remote_manifest_path()
	m.data = wexec_remote_manifest_text()
	m.length = strlen(m.data)
	m.hash = wexec_remote_hash_bytes(m.data, m.length)
	files.push(m)
	return files


char* wexec_remote_index_text(list[wexec_remote_file*] files):
	string_builder* s = string_new()
	for wexec_remote_file* f in files:
		string_append(s, f.hash)
		if (f.executable): string_append(s, c" 755 ")
		else: string_append(s, c" 644 ")
		string_append(s, f.path)
		string_append_char(s, 10)
	char* text = s.data
	free(s)
	return text


# A ustar member "objects/<sha256>": the name always fits the 100-byte
# field, so no prefix or pax header is ever needed.
void wexec_remote_tar_octal(char* h, int offset, int digits, int value):
	int i = digits - 1
	while (i >= 0):
		h[offset + i] = '0' + (value & 7)
		value = value >> 3
		i = i - 1
	h[offset + digits] = 0


void wexec_remote_tar_add(string_builder* tar, char* name, char* data, int length):
	char* h = cast(char*, malloc(512))
	for i in range(512): h[i] = 0
	int n = strlen(name)
	for i in range(n): h[i] = name[i]
	wexec_remote_tar_octal(h, 100, 7, 420)
	wexec_remote_tar_octal(h, 108, 7, 0)
	wexec_remote_tar_octal(h, 116, 7, 0)
	wexec_remote_tar_octal(h, 124, 11, length)
	wexec_remote_tar_octal(h, 136, 11, 0)
	h[156] = '0'
	char* magic = c"ustar"
	for i in range(5): h[257 + i] = magic[i]
	h[263] = '0'
	h[264] = '0'
	for i in range(8): h[148 + i] = ' '
	int sum = 0
	for i in range(512): sum = sum + (h[i] & 255)
	wexec_remote_tar_octal(h, 148, 6, sum)
	h[155] = ' '
	string_append_bytes(tar, h, 512)
	free(h)
	if (length > 0): string_append_bytes(tar, data, length)
	int pad = (512 - (length % 512)) % 512
	for i in range(pad): string_append_char(tar, 0)


# Runs the transport with a remote sh script. capture = 1 collects
# stdout (the output then goes to *out); otherwise the remote output
# streams straight to ours. Returns the decoded exit status, or -1 when
# the transport cannot start.
int wexec_remote_ssh(char* script, char* input, int input_length, int capture, process_result** out):
	char* program = env_get(c"WEXEC_REMOTE_SSH")
	if ((program == 0) || (program[0] == 0)): program = c"ssh"
	char* resolved = wexec_resolve_program(program)
	if (resolved == 0):
		wexec_error2(c"remote: cannot find ", program)
		return -1
	string_builder* command = string_new()
	string_append(command, c"sh -c ")
	wexec_remote_append_quoted(command, script)
	char** argv = strv_new(3)
	strv_set(argv, 0, program)
	strv_set(argv, 1, wexec_remote_host)
	strv_set(argv, 2, command.data)
	if (capture):
		process_result* result = process_run_bytes(resolved, argv, 0, input, input_length, 0)
		if (result == 0):
			wexec_error2(c"remote: cannot run ", program)
			return -1
		*out = result
		return result.status
	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_pipe
	process* p = process_spawn(resolved, argv, opts)
	if (p == 0):
		wexec_error2(c"remote: cannot run ", program)
		return -1
	int offset = 0
	while (offset < input_length):
		int written = write(p.stdin_fd, input + offset, input_length - offset)
		if (written <= 0): offset = input_length
		else: offset = offset + written
	process_close_stdin(p)
	return process_wait(p)


# The script prefix every round shares: strict, byte-order sorting
# (comm needs the same collation as sort), inside the remote dir.
void wexec_remote_script_start(string_builder* s):
	string_append(s, c"set -e\nexport LC_ALL=C\nmkdir -p ")
	wexec_remote_append_quoted(s, wexec_remote_dir())
	string_append(s, c"/objects\ncd ")
	wexec_remote_append_quoted(s, wexec_remote_dir())
	string_append_char(s, 10)


void wexec_remote_append_targets(string_builder* s, list[char*] requested):
	for char* name in requested:
		string_append_char(s, ' ')
		wexec_remote_append_quoted(s, name)


char* wexec_remote_sync_script():
	string_builder* s = string_new()
	wexec_remote_script_start(s)
	string_append(s, c"cat > index.new\n")
	string_append(s, c"while read -r h m p; do [ -f \"objects/$h\" ] || echo \"$h\"; done < index.new | sort -u\n")
	char* text = s.data
	free(s)
	return text


char* wexec_remote_run_script(list[char*] requested):
	string_builder* s = string_new()
	wexec_remote_script_start(s)
	# Unpack the missing objects, then bring base/ to the new index:
	# lines only in the old index are removed, lines only in the new one
	# are (re)written. The index is committed only after that succeeds,
	# so an interrupted sync redoes its diff next time.
	string_append(s, c"tar -xf -\nmkdir -p base\ntouch index.base\n")
	string_append(s, c"sort index.base > index.old.sorted\nsort index.new > index.new.sorted\n")
	string_append(s, c"comm -23 index.old.sorted index.new.sorted | while read -r h m p; do rm -f \"base/$p\"; done\n")
	string_append(s, c"comm -13 index.old.sorted index.new.sorted | while read -r h m p; do mkdir -p \"base/$(dirname \"$p\")\"; cp \"objects/$h\" \"base/$p\"; chmod \"$m\" \"base/$p\"; done\n")
	string_append(s, c"mv index.new index.base\n")
	# A fresh run/ per run; the previous bin/ (with any shipped bin/
	# inputs laid over it) and seed carry over.
	string_append(s, c"rm -rf run.new outputs.wbun\ncp -Rp base run.new\n")
	string_append(s, c"if [ -d run/bin ]; then if [ -d run.new/bin ]; then cp -Rp run.new/bin/. run/bin/; rm -rf run.new/bin; fi; mv run/bin run.new/bin; fi\n")
	string_append(s, c"if [ -f run/w ]; then mv run/w run.new/w; fi\n")
	# Declared outputs land beside sources a partial tree may not have
	# shipped (graphics/ui/font_data.w with nothing else under
	# graphics/ui/), so their directories are made up front.
	map[char*, int] made = new map[char*, int]
	for char* name in wexec_closure:
		json_value* outputs = jfield_array(wexec_targets[name], c"outputs")
		if (outputs == 0): continue
		int i = 0
		while (i < json_array_length(outputs)):
			json_value* output = json_array_get(outputs, i)
			i = i + 1
			if (output.type != json_type_string()): continue
			if (wexec_remote_shippable_path(output.string_value) == 0): continue
			char* dir = strclone(output.string_value)
			int slash = -1
			int j = 0
			while (dir[j] != 0):
				if (dir[j] == '/'): slash = j
				j = j + 1
			if (slash <= 0): continue
			dir[slash] = 0
			if (dir in made): continue
			made[dir] = 1
			string_append(s, c"mkdir -p run.new/")
			wexec_remote_append_quoted(s, dir)
			string_append_char(s, 10)
	string_append(s, c"rm -rf run\nmv run.new run\ncd run\n")
	string_append(s, c"WBUILD_BOOTSTRAP_MANIFEST=")
	wexec_remote_append_quoted(s, wexec_remote_manifest_path())
	string_append(s, c" sh ./wbuild -f ")
	wexec_remote_append_quoted(s, wexec_remote_manifest_path())
	if (wexec_no_cache): string_append(s, c" --no-cache")
	if (wexec_keep_going): string_append(s, c" --keep-going")
	wexec_remote_append_targets(s, requested)
	string_append(s, c"\n./bin/wexec -f ")
	wexec_remote_append_quoted(s, wexec_remote_manifest_path())
	string_append(s, c" --write-bundle ../outputs.wbun")
	wexec_remote_append_targets(s, requested)
	string_append_char(s, 10)
	char* text = s.data
	free(s)
	return text


char* wexec_remote_fetch_script():
	string_builder* s = string_new()
	wexec_remote_script_start(s)
	string_append(s, c"cat outputs.wbun\n")
	char* text = s.data
	free(s)
	return text


void wexec_remote_note(char* message):
	wstream* out = stdout_writer()
	stream_write_cstr(out, c"wexec: remote ")
	stream_write_cstr(out, wexec_remote_host)
	stream_write_cstr(out, c": ")
	stream_write_line(out, message)
	stream_flush(out)


# Keys every closure target (dependency order, so each sees its
# dependencies' keys) and reports whether the requested targets are
# already satisfied by the local stamp or W_CACHE_URL -- then nothing
# needs to go remote.
int wexec_remote_satisfied(list[char*] requested):
	for char* name in wexec_closure:
		char* key = wexec_cache_key(name, wexec_targets[name])
		if (key != 0): wexec_keys[name] = key
	if (wexec_no_cache): return 0
	for char* name in requested:
		char* key = wexec_keys.get(name, 0)
		if (key == 0): return 0
		json_value* target = wexec_targets[name]
		if (wexec_cache_fresh(name, key, target) == 0):
			if (wexec_cache_remote_try(name, key, target) == 0): return 0
		else: wexec_print_target_header(name, c" (cached)")
	return 1


int wexec_remote_execute(list[char*] requested):
	if (wexec_remote_host[0] == 0 || wexec_remote_host[0] == '-'):
		wexec_error2(c"--remote needs a host name, not ", wexec_remote_host)
		return 1
	if (wexec_deps_usable() == 0):
		wexec_error(c"--remote needs bin/wv2 to compute the import closures it ships; run ./wbuild first")
		return 1
	if (wexec_remote_collect_closure(requested)): return 1
	if (wexec_remote_satisfied(requested)): return 0

	list[wexec_remote_file*] files = wexec_remote_index_files(wexec_remote_collect_paths())
	char* index = wexec_remote_index_text(files)
	process_result* sync = 0
	int status = wexec_remote_ssh(wexec_remote_sync_script(), index, strlen(index), 1, &sync)
	if (status != 0):
		if (sync != 0): write(2, sync.stderr_text, sync.stderr_length)
		wexec_error(cstr(f"remote: syncing with {wexec_remote_host} failed (exit status {status})"))
		return 1
	map[char*, int] missing = new map[char*, int]
	string_builder* line = string_new()
	for i in range(sync.stdout_length):
		if (sync.stdout_text[i] == 10):
			if (line.length > 0): missing[strclone(line.data)] = 1
			string_clear(line)
		else: string_append_char(line, sync.stdout_text[i])
	string_free(line)
	process_result_free(sync)

	string_builder* tar = string_new()
	int uploaded = 0
	int upload_bytes = 0
	for wexec_remote_file* f in files:
		if (missing.get(f.hash, 0) == 0): continue
		missing[f.hash] = 0
		int length = f.length
		char* data = f.data
		if (data == 0): data = wexec_read_file_bytes(f.path, &length)
		if (data == 0):
			wexec_error2(c"remote: cannot read ", f.path)
			return 1
		wexec_remote_tar_add(tar, cstr(f"objects/{f.hash}"), data, length)
		if (f.data == 0): free(data)
		uploaded = uploaded + 1
		upload_bytes = upload_bytes + length
	for i in range(1024): string_append_char(tar, 0)
	wexec_remote_note(cstr(f"uploading {uploaded} of {files.length} input files ({upload_bytes} bytes)"))

	status = wexec_remote_ssh(wexec_remote_run_script(requested), tar.data, tar.length, 0, 0)
	string_free(tar)
	if (status != 0):
		wexec_error(cstr(f"remote: build on {wexec_remote_host} failed (exit status {status})"))
		return 1

	process_result* fetched = 0
	status = wexec_remote_ssh(wexec_remote_fetch_script(), 0, 0, 1, &fetched)
	if (status != 0):
		if (fetched != 0): write(2, fetched.stderr_text, fetched.stderr_length)
		wexec_error(cstr(f"remote: fetching outputs from {wexec_remote_host} failed (exit status {status})"))
		return 1
	int restored = 0
	int pos = 0
	if (wexec_bundle_check_magic(fetched.stdout_text, fetched.stdout_length, &pos)):
		restored = wexec_bundle_read_uint(fetched.stdout_text, fetched.stdout_length, &pos)
	if ((restored < 0) || (wexec_bundle_unpack(fetched.stdout_text, fetched.stdout_length) == 0)):
		wexec_error(cstr(f"remote: corrupt output bundle from {wexec_remote_host}"))
		return 1
	process_result_free(fetched)
	wexec_remote_note(cstr(f"restored {restored} output files"))

	# The outputs now on disk are what these keys describe: stamp them,
	# and share them when this checkout pushes to the remote cache.
	for char* name in requested:
		char* key = wexec_keys.get(name, 0)
		if (key == 0): continue
		wexec_cache_store(name, key)
		wexec_cache_remote_push_if_enabled(name, key)
	return 0


# --write-bundle <path> target...: the host half of --remote. Bundles
# the requested targets' declared outputs (deduplicated, in order) into
# one file; a declared output that does not exist is an error.
int wexec_write_bundle(char* path, list[char*] requested):
	list[char*] paths = new list[char*]
	map[char*, int] seen = new map[char*, int]
	for char* name in requested:
		json_value* target = wexec_targets.get(name, 0)
		if (target == 0):
			wexec_error2(c"unknown target ", name)
			return 1
		if (wexec_bundle_add_outputs(target, paths, seen) == 0):
			wexec_error2(c"\"outputs\" entries must be strings in target ", name)
			return 1
	int length = 0
	char* bundle = wexec_bundle_build_paths(paths, &length)
	if (bundle == 0):
		wexec_error(c"--write-bundle: a declared output is missing")
		return 1
	# 577 = O_WRONLY | O_CREAT | O_TRUNC, 420 = rw-r--r--
	int fd = open(path, 577, 420)
	if (fd < 0):
		wexec_error2(c"--write-bundle: cannot write ", path)
		return 1
	int written = write(fd, bundle, length)
	close(fd)
	free(bundle)
	if (written != length):
		wexec_error2(c"--write-bundle: cannot write ", path)
		return 1
	return 0


/* Advisory single-writer lock on the managed bin/ directory
(docs/projects/ai_tooling_next_steps.md, "Two ./wbuild/wexec invocations
racing in the same worktree" bullet): a foregrounded './wbuild verify'
and a still-running backgrounded './wbuild test_changed' in the same
worktree both write/execute the same bin/wv2, and the loser's compile
just dies with a bare "could not open output file". main() now takes
this lock right before it runs any target's steps (wexec_execute,
below), so a second overlapping invocation fails fast with a clear
message instead of silently corrupting the first one's output.

Scope is per managed bin/ directory, not global: the lock file lives at
"bin/.wexec_lock", relative to the current working directory -- the same
convention "bin/.wexec_cache/" and "bin/.wexec_deps_cache" already use.
Two unrelated worktrees never collide because each has its own, entirely
separate "bin/".

Reentrancy: test targets and suite drivers launch nested wexec processes
against the same bin/. WEXEC_LOCK_HELD=1 lets them share their ancestor's
lock; trying to acquire it again would fail (or deadlock if we waited).
This marker is inherited through intermediate programs too. It does NOT
serialize siblings: at -j > 1 the ancestor continues other workers while
waiting for a nested run. Manifests must use disjoint outputs or atomic
publication for artifacts those siblings can execute. In particular,
bootstrap compiler steps use atomic_output: each worker builds a private
sibling file and renames it over the public executable only on success.
Readers keep the old inode until exit; new execs see a complete binary.
Private stage names also prevent concurrent nested publishers from sharing
one .stage file. This remains necessary across different -f manifests,
whose independent cache stamps may both miss for the same output (#548).

Mechanism: O_CREAT|O_EXCL (193 = O_WRONLY|O_CREAT|O_EXCL, the same
combination libs/extras/vcs/cas.w's cas_store_bytes uses) so at most one
caller ever wins the create; the winner writes its own pid, decimal, no
trailing newline. A loser reads the pid back and checks it is still
alive via kill(pid, 0) -- POSIX's null-signal existence probe, sent to no
one, just an ESRCH/exists check. This is more portable across the arches
wexec.w targets than parsing /proc: arm64_darwin has no procfs at all,
so a /proc/<pid> check would read every live macOS lock as stale. If the
recorded pid is dead, the lock is stale -- left behind by a SIGKILLed
holder (no unwind, no release) or by any of the many direct exit() calls
reachable from this process's own dependency graph (defer does not run
on exit()/panic paths yet, see docs/projects/defer.md's "Possible future
work" -- an in-region exit() leaves the same shape of stale lock a
SIGKILL would, and self-heals the same way) -- so it is reclaimed and the
create retried once. Release is a plain 'defer' registered right after a
successful acquire in main(), so it fires on every return path taken
after that point (grammar/defer.w, docs/projects/defer.md). */

char* wexec_lock_file():
	# Overridable so wexec_lock_test can exercise acquire/reclaim against
	# a scratch path while an outer wexec (the one running the test
	# suite) holds the real bin/.wexec_lock -- the test must never touch
	# the live outer lock, or the single-writer guarantee is void for
	# the rest of that run.
	char* override = env_get(c"WEXEC_LOCK_FILE")
	if (override != 0):
		return override
	return c"bin/.wexec_lock"


int wexec_lock_is_reentrant():
	return env_get(c"WEXEC_LOCK_HELD") != 0


void wexec_lock_mark_children():
	environ_ptr = cast(int, env_copy_with(env_current(), c"WEXEC_LOCK_HELD", c"1"))


# 1 when a process with this pid currently exists (see the block comment
# above for why kill(pid, 0) instead of /proc). kill returns -EPERM (-1)
# for a process that exists but this user may not signal (e.g. pid 1
# probed from an unprivileged CI runner) -- existence is all the
# null-signal probe asks, so only ESRCH means the holder is gone.
int wexec_pid_alive(int pid):
	if (pid <= 0): return 0
	int r = kill(pid, 0)
	if (r >= 0): return 1
	return r == -1


int wexec_lock_read_pid(char* path):
	char* text = file_read_text(path)
	if (text == 0): return 0
	int pid = atoi(text)
	free(text)
	return pid


# At most one caller ever sees fd >= 0 here for a given path: O_EXCL
# fails every later attempt while the file exists.
int wexec_lock_try_create(char* path):
	# 193 = O_WRONLY | O_CREAT | O_EXCL, 420 = rw-r--r--
	int fd = open(path, 193, 420)
	if (fd < 0): return 0
	char* pid_text = itoa(getpid())
	write(fd, pid_text, strlen(pid_text))
	free(pid_text)
	close(fd)
	return 1


void wexec_lock_conflict(char* path, int pid):
	wstream* err = stderr_writer()
	stream_write_line(err, cstr(f"wexec: another build is running in this directory (pid {pid}); remove {path} if stale"))
	stream_flush(err)


# Acquires the per-bin-directory build lock, or reports why it could not
# and returns 0 (the caller exits nonzero without ever having created the
# lock file). A nested wexec invocation spawned by a step of an outer,
# already-locked wexec (see the block comment above) always returns 1
# without touching the lock file at all.
int wexec_lock_acquire():
	if (wexec_lock_is_reentrant()): return 1
	char* path = wexec_lock_file()
	if (wexec_lock_try_create(path)):
		wexec_lock_held = 1
		wexec_lock_mark_children()
		return 1
	int pid = wexec_lock_read_pid(path)
	if (wexec_pid_alive(pid)):
		wexec_lock_conflict(path, pid)
		return 0
	# Stale: a dead pid (SIGKILL, crash, or an exit() bypassing defer --
	# see the block comment above) means nobody is coming back to release
	# this lock. Reclaim by renaming the stale file to a per-contender
	# name first: of two contenders reclaiming at once exactly one
	# rename succeeds, and the loser (whose rename finds the name gone)
	# falls through to the retry create below -- the previous
	# unlink-then-recreate shape let the loser's unlink remove the
	# WINNER's freshly created lock, leaving two live "exclusive"
	# holders. If the rename instead captured a fresh lock (created by a
	# faster reclaimer between our liveness read and the rename), its
	# recorded pid is alive: put it back and report the conflict.
	# Residual window (accepted): a lock captured between a winner's
	# O_EXCL create and its pid write reads as empty -> pid 0 -> not
	# alive, and is reclaimed as if stale.
	char* reclaim = cstr(f"{path}.reclaim.{getpid()}")
	if (rename(path, reclaim) >= 0):
		int captured = wexec_lock_read_pid(reclaim)
		if (wexec_pid_alive(captured)):
			rename(reclaim, path)
			free(reclaim)
			wexec_lock_conflict(path, captured)
			return 0
		unlink(reclaim)
	free(reclaim)
	if (wexec_lock_try_create(path)):
		wexec_lock_held = 1
		wexec_lock_mark_children()
		return 1
	wexec_error2(c"cannot acquire build lock: ", path)
	return 0


# Registered via 'defer' immediately after a successful wexec_lock_acquire
# in main(), so it runs on every return path taken after that point. A
# no-op when this process never actually created the lock (a reentrant
# nested run, or main() returning before the lock was ever attempted).
void wexec_lock_release():
	if (wexec_lock_held == 0): return
	wexec_lock_held = 0
	unlink(wexec_lock_file())


# SIGHUP/SIGINT/SIGTERM handler (installed in main, only for the
# outermost invocation on a platform with process groups): SIGKILL every
# live worker's process group -- taking their step children and
# grandchildren with them -- release the bin/ lock, and exit with the
# shell's 128+signum convention. Without this, interrupting wexec (a
# Ctrl-C, a caller's `timeout`) left run-step children running; a hung
# test binary then held bin/ paths open and the next compile died in a
# misleading ETXTBSY assert (docs/projects/ai_tooling_next_steps.md,
# 2026-07-28). Workers inherit the handler across fork: a worker
# signaled directly takes down its own group (itself included), and its
# cleared live table (wexec_launch) keeps it away from its siblings.
# Async-signal caution: only word reads/writes and plain syscalls here,
# no allocation.
void wexec_on_termination(int sig):
	if (wexec_worker_group): wexec_process_group_kill(getpid())
	int i = 0
	while (i < wexec_live_worker_cap):
		int pid = wexec_live_worker_pids[i]
		if (pid > 0):
			# The group first, then the leader directly -- covering the
			# window where a just-forked worker has not entered its
			# group yet.
			wexec_process_group_kill(pid)
			kill(pid, 9)
		i = i + 1
	wexec_lock_release()
	exit(128 + sig)


# The whole executor behind bin/wexec (tools/wexec_main.w is its entry
# point; tools/wbuildd.w's build RPC runs it in a forked child).
int wexec_main(int argc, int argv):
	deps_cache_path = c"bin/.wexec_deps_cache"
	deps_cache_sha = 1
	wexec_jobs = 0
	char* manifest_path = 0
	char* timings_path = 0
	list[char*] requested = new list[char*]
	int list_only = 0
	int list_json = 0
	char* explain_cache_target = 0
	char* trace_target = 0
	int hermetic = 0
	char* write_bundle_path = 0
	int i = 1
	while (i < argc):
		char** arg = argv + i * __word_size__
		if (strcmp(*arg, c"-f") == 0):
			i = i + 1
			if (i >= argc):
				wexec_usage()
				return 1
			char** value = argv + i * __word_size__
			manifest_path = *value
			wexec_stamp_manifest = manifest_path
		else if (strcmp(*arg, c"--shard") == 0):
			i = i + 1
			if (i >= argc):
				wexec_error(c"--shard requires I/N (zero-based, 0 <= I < N)")
				return 1
			char** shard_value = argv + i * __word_size__
			if (wexec_parse_shard(*shard_value) == 0):
				wexec_error(c"--shard requires I/N (zero-based, 0 <= I < N)")
				return 1
		else if (strcmp(*arg, c"--shard-costs") == 0):
			i = i + 1
			if (i >= argc):
				wexec_usage()
				return 1
			char** costs_value = argv + i * __word_size__
			wexec_shard_costs_path = *costs_value
		else if (strcmp(*arg, c"--timings") == 0):
			i = i + 1
			if (i >= argc):
				wexec_usage()
				return 1
			char** timings_value = argv + i * __word_size__
			timings_path = *timings_value
		else if (strcmp(*arg, c"--list") == 0): list_only = 1
		else if (strcmp(*arg, c"--json") == 0): list_json = 1
		else if (strcmp(*arg, c"--explain-cache") == 0):
			i = i + 1
			if (i >= argc):
				wexec_usage()
				return 1
			char** target_value = argv + i * __word_size__
			explain_cache_target = *target_value
		else if (strcmp(*arg, c"--trace") == 0):
			i = i + 1
			if (i >= argc):
				wexec_usage()
				return 1
			char** trace_value = argv + i * __word_size__
			trace_target = *trace_value
		else if (strcmp(*arg, c"--hermetic") == 0): hermetic = 1
		else if (starts_with(*arg, c"--remote=")):
			char* host_arg = *arg
			wexec_remote_host = host_arg + 9
		else if (starts_with(*arg, c"--remote-dir=")):
			char* dir_arg = *arg
			wexec_remote_dir_arg = dir_arg + 13
		else if (strcmp(*arg, c"--write-bundle") == 0):
			i = i + 1
			if (i >= argc):
				wexec_usage()
				return 1
			char** bundle_value = argv + i * __word_size__
			write_bundle_path = *bundle_value
		else if (strcmp(*arg, c"--no-cache") == 0): wexec_no_cache = 1
		else if (strcmp(*arg, c"--keep-going") == 0): wexec_keep_going = 1
		else if (strcmp(*arg, c"--debug-alloc") == 0): wexec_debug_alloc = 1
		else if (strcmp(*arg, c"--debug-alloc-only") == 0): wexec_debug_alloc = 2
		else if (starts_with(*arg, c"--debug-alloc=")):
			char* list_arg = *arg
			wexec_debug_alloc = 1
			wexec_debug_alloc_list = list_arg + 14
		else if (starts_with(*arg, c"--debug-alloc-only=")):
			char* only_list_arg = *arg
			wexec_debug_alloc = 2
			wexec_debug_alloc_list = only_list_arg + 19
		else if (strcmp(*arg, c"--ordered-output") == 0): wexec_ordered_output = 1
		else if (strcmp(*arg, c"-j") == 0):
			i = i + 1
			if (i >= argc):
				wexec_usage()
				return 1
			char** jobs_value = argv + i * __word_size__
			wexec_jobs = atoi(*jobs_value)
		else if (starts_with(*arg, c"-j")):
			char* digits = *arg
			wexec_jobs = atoi(digits + 2)
		else: requested.push(*arg)
		i = i + 1
	if (wexec_jobs < 1): wexec_jobs = wexec_default_jobs()
	if (wexec_shard_costs_path != 0 && wexec_shard_count == 0):
		wexec_error(c"--shard-costs requires --shard")
		return 1
	if (wexec_remote_dir_arg != 0 && wexec_remote_host == 0):
		wexec_error(c"--remote-dir requires --remote=<host>")
		return 1
	if (wexec_remote_host != 0 && (wexec_shard_count != 0 || list_only || trace_target != 0 || explain_cache_target != 0 || write_bundle_path != 0)):
		wexec_error(c"--remote runs targets; it does not combine with --list, --shard, --trace, --explain-cache or --write-bundle")
		return 1
	if (wexec_debug_alloc && (wexec_remote_host != 0 || write_bundle_path != 0 || trace_target != 0)):
		wexec_error(c"--debug-alloc runs targets on this host; it does not combine with --remote, --write-bundle or --trace")
		return 1

	if (wexec_load_manifest(manifest_path)): return 1
	if (explain_cache_target != 0): return wexec_explain_cache(explain_cache_target)
	if (trace_target != 0): return wexec_trace_cmd(trace_target, hermetic)
	if (list_only && wexec_shard_count == 0):
		if (list_json): wexec_list_targets_json()
		else: wexec_list_targets()
		return 0

	# Direct-file UX (issue #323 stage 1): "[selector] <file>.w" in place
	# of a target name list. Recognized only in exactly these two shapes,
	# so every other invocation (including a literal target that happens
	# to be named like a selector) is untouched.
	char* direct_arch = 0
	char* direct_path = 0
	if ((requested.length == 1) && ends_with(requested[0], c".w")):
		direct_arch = c"x86"
		direct_path = requested[0]
	else if ((requested.length == 2) && wexec_selector_word(requested[0]) && ends_with(requested[1], c".w")):
		direct_arch = requested[0]
		direct_path = requested[1]
	if (direct_path != 0):
		char* resolved = wexec_resolve_direct_file(direct_arch, direct_path)
		if (resolved == 0): return 1
		requested = new list[char*]
		requested.push(resolved)

	if (requested.length == 0):
		wexec_usage()
		wexec_list_targets()
		return 1
	if (write_bundle_path != 0): return wexec_write_bundle(write_bundle_path, requested)

	if (wexec_shard_count):
		requested = wexec_select_shard(requested)
		if (requested == 0): return 1
		if (list_only):
			wstream* out = stdout_writer()
			for char* name in requested:
				if (list_json): wexec_list_json_one(out, name)
				else: stream_write_line(out, name)
			stream_flush(out)
			return 0

	# From here on we actually run target steps that can write into bin/
	# (compiles, links, caches) -- take the single-writer lock on this
	# invocation's managed bin/ directory first. See the block comment
	# above wexec_lock_file for the full design (per-bin-dir scope,
	# reentrant skip for wexec's own nested test-harness invocations).
	if (wexec_lock_acquire() == 0): return 1
	defer wexec_lock_release()

	if (wexec_remote_host != 0):
		int remote_failed = wexec_remote_execute(requested)
		if (deps_dirty): deps_cache_save()
		if (remote_failed): return 1
		wexec_completed = requested.length
		wexec_report_ok()
		return 0

	# Run-step child cleanup (docs/projects/wexec.md, "Run-step timeouts
	# and child cleanup"): only the outermost invocation -- the one that
	# actually created the lock -- manages process groups. A nested
	# wexec (a test-harness step of an outer run) leaves its workers in
	# the outer worker's group, so the outer sweep covers them; win64
	# and arm64_darwin report unsupported and keep their pre-existing
	# behavior (tools/__arch__/wexec_platform.w).
	if (wexec_process_groups_supported && wexec_lock_held):
		wexec_groups_active = 1
		wexec_live_worker_cap = wexec_jobs
		wexec_live_worker_pids = cast(int*, malloc(wexec_jobs * __word_size__))
		int slot = 0
		while (slot < wexec_jobs):
			wexec_live_worker_pids[slot] = 0
			slot = slot + 1
		if (wexec_install_termination_handler(cast(int, wexec_on_termination)) == 0):
			wexec_error(c"cannot install termination handlers")
			return 1

	if (timings_path != 0):
		if (wexec_timings_open(timings_path) == 0): return 1
	int failed = wexec_execute(requested)
	if (wexec_timings_finish(failed)): failed = 1
	# Cache keys (and any recomputed import closures) are computed in
	# the parent only, so the closure cache is saved here once, after
	# the run — on failure too, so a red run still keeps its deps work.
	if (deps_dirty): deps_cache_save()
	if (failed): return 1
	wexec_report_ok()
	return 0
