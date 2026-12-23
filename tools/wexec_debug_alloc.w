/*
wexec --debug-alloc: run a target's programs under test with the
guard-page debug allocator (lib/memory_debug.w, W_DEBUG_ALLOC=1), and
nothing else.

The allocator is selected by an environment variable that every W
program reads, so exporting it around a whole './wbuild tests' would
also put the compiler, wexec and every helper tool on it. They hold
their allocations for the whole run and exhaust vm.max_map_count long
before a test starts. This pass instead rewrites the requested targets
in memory: a step gets "W_DEBUG_ALLOC=1" added to its "env" when its
program is one the same target compiled in an earlier step, for the
host's own x86 or x64 Linux target. That is the test binary. Compile
steps, shell helpers, fixture runners and programs built by other
targets are left alone.

A step is also left alone when:

  - its program can start other programs: its import closure contains
    lib/process.w. A child inherits the environment, so the compilers
    and tools such a test harness starts would run under the debug
    allocator too, several times slower each, and the harness itself
    allocates next to nothing;
  - it already chooses its allocator (W_DEBUG_ALLOC or W_TEST_LEAKS in
    its "env" or in an 'env NAME=value program' wrapper);
  - it is a sandbox step, which accepts no environment;
  - its target matches a line of tools/debug_alloc_exclude.txt, the one
    checked-in list of tests that cannot run under the debug allocator.
    Each line is a target name pattern ('*' matches any run of
    characters), white space, then the reason, which is required.

--debug-alloc-only does the same and then runs only the targets the
pass changed, with what they depend on. The others would run exactly
as in an ordinary run, which the suite's own CI already does; leaving
them out is what makes the nightly run affordable.

Because the rewrite changes the target's definition, a cacheable
target's content key changes with it: a debug-allocator run never
reuses the stamp of an ordinary run, or the reverse. Targets the pass
does not touch keep their keys, so the toolchain is built once.

docs/testing.md, "The suite under the debug allocator", is the user
documentation.
*/
import lib.lib
import lib.file
import lib.str
import structures.string
import structures.json
import tools.manifest_json


# --debug-alloc=<path> names another exclusion list (the tool's own
# test does).
char* wexec_debug_alloc_list

# The targets the pass changed, in closure order.
list[char*] wexec_debug_alloc_changed


char* wexec_debug_alloc_list_path():
	if (wexec_debug_alloc_list != 0): return wexec_debug_alloc_list
	return c"tools/debug_alloc_exclude.txt"


# '*' matches any run of characters, every other character itself.
int wexec_debug_alloc_glob(char* pattern, char* name):
	if (pattern[0] == 0): return name[0] == 0
	if (pattern[0] == '*'):
		if (wexec_debug_alloc_glob(pattern + 1, name)): return 1
		if (name[0] == 0): return 0
		return wexec_debug_alloc_glob(pattern, name + 1)
	if (pattern[0] != name[0]): return 0
	return wexec_debug_alloc_glob(pattern + 1, name + 1)


int wexec_debug_alloc_blank(int c):
	return (c == ' ') || (c == 9) || (c == 13)


# Target patterns of the exclusion list, or 0 after printing which line
# is malformed. A missing default list excludes nothing; a list named on
# the command line has to exist.
list[char*] wexec_debug_alloc_read_list(char* path):
	list[char*] patterns = new list[char*]
	list[char*] lines = file_read_lines(path)
	if (lines == 0):
		if (wexec_debug_alloc_list == 0): return patterns
		print_error(cstr(f"wexec: error: cannot read the --debug-alloc exclusion list {path}\n"))
		return 0
	int number = 0
	for char* line in lines:
		number = number + 1
		int start = 0
		while (wexec_debug_alloc_blank(line[start])): start = start + 1
		if ((line[start] == 0) || (line[start] == '#')): continue
		int end = start
		while ((line[end] != 0) && (wexec_debug_alloc_blank(line[end]) == 0)): end = end + 1
		int reason = end
		while (wexec_debug_alloc_blank(line[reason])): reason = reason + 1
		if (line[reason] == 0):
			print_error(cstr(f"wexec: error: {path}:{number}: an excluded target needs a reason after its name\n"))
			return 0
		char* pattern = strclone(line + start)
		pattern[end - start] = 0
		patterns.push(pattern)
	return patterns


int wexec_debug_alloc_excluded(list[char*] patterns, char* name):
	for char* pattern in patterns:
		if (wexec_debug_alloc_glob(pattern, name)): return 1
	return 0


int wexec_debug_alloc_chooses_allocator(char* assignment):
	return starts_with(assignment, c"W_DEBUG_ALLOC=") || starts_with(assignment, c"W_TEST_LEAKS=")


# A W compile whose output runs on this host with the Linux allocator:
# 'bin/wv2 [x86|x64] [flags] root.w -o out'. Returns the output path, or
# 0 for any other step (including cross targets such as arm64 or win64).
char* wexec_debug_alloc_compile_output(json_value* cmd):
	int n = json_array_length(cmd)
	json_value* program = json_array_get(cmd, 0)
	if (program.type != json_type_string()): return 0
	char* path = program.string_value
	int slash = -1
	int i = 0
	while (path[i] != 0):
		if (path[i] == '/'): slash = i
		i = i + 1
	char* base = path + slash + 1
	if ((starts_with(base, c"wv") == 0) && (strcmp(path, c"./w") != 0)): return 0
	char* output = 0
	i = 1
	while (i < n):
		json_value* piece = json_array_get(cmd, i)
		i = i + 1
		if (piece.type != json_type_string()): return 0
		char* word = piece.string_value
		if ((strcmp(word, c"-o") == 0) && (i < n)):
			json_value* out = json_array_get(cmd, i)
			if (out.type == json_type_string()): output = out.string_value
		else if (starts_with(word, c"arm64") || (strcmp(word, c"win64") == 0) || (strcmp(word, c"wasm") == 0)): return 0
	return output


# The program a step runs: argv[0], or the program behind an
# 'env NAME=value ...' wrapper. *chooses is set when the wrapper already
# picks an allocator.
char* wexec_debug_alloc_step_program(json_value* cmd, int* chooses):
	*chooses = 0
	int n = json_array_length(cmd)
	json_value* first = json_array_get(cmd, 0)
	if (first.type != json_type_string()): return 0
	if (strcmp(first.string_value, c"env") != 0): return first.string_value
	int i = 1
	while (i < n):
		json_value* piece = json_array_get(cmd, i)
		if (piece.type != json_type_string()): return 0
		char* word = piece.string_value
		int eq = 0
		while ((word[eq] != 0) && (word[eq] != '=')): eq = eq + 1
		if ((word[eq] == 0) || (word[0] == '-')): return word
		if (wexec_debug_alloc_chooses_allocator(word)): *chooses = 1
		i = i + 1
	return 0


int wexec_debug_alloc_env_chooses(json_value* step):
	json_value* env = json_object_get(step, c"env")
	if (env == 0): return 0
	if (env.type == json_type_string()): return wexec_debug_alloc_chooses_allocator(env.string_value)
	if (env.type != json_type_array()): return 1
	for i in range(json_array_length(env)):
		json_value* entry = json_array_get(env, i)
		if (entry.type != json_type_string()): return 1
		if (wexec_debug_alloc_chooses_allocator(entry.string_value)): return 1
	return 0


void wexec_debug_alloc_set(json_value* step):
	json_value* env = json_object_get(step, c"env")
	json_value* merged = json_array()
	if (env != 0):
		if (env.type == json_type_string()): json_array_push(merged, json_string(env.string_value))
		else:
			for i in range(json_array_length(env)): json_array_push(merged, json_clone(json_array_get(env, i)))
	json_array_push(merged, json_string(c"W_DEBUG_ALLOC=1"))
	json_object_set(step, c"env", merged)


# In tools/wexec.w, next to the import-closure cache it reads: 1 when a
# program the compile step builds can start other programs.
int wexec_step_spawns(json_value* step);


# Rewrites one target's steps. Returns how many steps now run under the
# debug allocator; *spawners counts the programs left alone because
# they start other programs.
int wexec_debug_alloc_target(json_value* target, int* spawners):
	json_value* steps = jfield_array(target, c"steps")
	if (steps == 0): return 0
	list[char*] built = new list[char*]
	int changed = 0
	for s in range(json_array_length(steps)):
		json_value* step = json_array_get(steps, s)
		if (step.type != json_type_object()): continue
		json_value* cmd = jfield_array(step, c"cmd")
		if ((cmd == 0) || (json_array_length(cmd) < 1)): continue
		int chooses = 0
		char* program = wexec_debug_alloc_step_program(cmd, &chooses)
		if (program != 0):
			int is_built = 0
			for char* candidate in built:
				if (strcmp(candidate, program) == 0): is_built = 1
			if (is_built && (chooses == 0) && (json_object_get(step, c"sandbox") == 0) && (wexec_debug_alloc_env_chooses(step) == 0)):
				wexec_debug_alloc_set(step)
				changed = changed + 1
		char* output = wexec_debug_alloc_compile_output(cmd)
		if (output != 0):
			if (wexec_step_spawns(step)): *spawners = *spawners + 1
			else: built.push(output)
	return changed


# Marks 'name' and everything it depends on.
void wexec_debug_alloc_need(map[char*, json_value*] targets, map[char*, int] needed, char* name):
	if (needed.get(name, 0)): return
	needed[name] = 1
	json_value* target = targets.get(name, 0)
	if (target == 0): return
	json_value* deps = jfield_array(target, c"deps")
	if (deps == 0): return
	for i in range(json_array_length(deps)):
		json_value* dep = json_array_get(deps, i)
		if (dep.type == json_type_string()): wexec_debug_alloc_need(targets, needed, dep.string_value)


# --debug-alloc-only: the targets of 'names' (in their order) that the
# pass changed, what they depend on, and 'always' (the generated-source
# targets every run builds first). An umbrella target is dropped with
# the members it would only have run as usual.
list[char*] wexec_debug_alloc_restrict(list[char*] names, map[char*, json_value*] targets, list[char*] always):
	map[char*, int] needed = new map[char*, int]
	for char* name in wexec_debug_alloc_changed: wexec_debug_alloc_need(targets, needed, name)
	for char* name in always: wexec_debug_alloc_need(targets, needed, name)
	list[char*] kept = new list[char*]
	for char* name in names:
		if (needed.get(name, 0)): kept.push(name)
	print_error(cstr(f"wexec: --debug-alloc-only: running {kept.length} of {names.length} target(s); the rest run no program on the debug allocator\n"))
	return kept


# Applies the pass to the targets about to run. Returns 0 on success, 1
# when the exclusion list is malformed.
int wexec_debug_alloc_apply(list[char*] names, map[char*, json_value*] targets):
	list[char*] patterns = wexec_debug_alloc_read_list(wexec_debug_alloc_list_path())
	if (patterns == 0): return 1
	wexec_debug_alloc_changed = new list[char*]
	int steps = 0
	int affected = 0
	int excluded = 0
	int spawners = 0
	for char* name in names:
		if (wexec_debug_alloc_excluded(patterns, name)):
			excluded = excluded + 1
			continue
		int changed = wexec_debug_alloc_target(targets[name], &spawners)
		steps = steps + changed
		if (changed > 0):
			affected = affected + 1
			wexec_debug_alloc_changed.push(name)
	print_error(cstr(f"wexec: --debug-alloc: W_DEBUG_ALLOC=1 on {steps} step(s) of {affected} target(s); {spawners} program(s) left alone because they start other programs; {excluded} target(s) excluded by {wexec_debug_alloc_list_path()}\n"))
	return 0
