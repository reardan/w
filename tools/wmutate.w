# wbuild: binary=wmutate arch=x64 input=tools/wmutate.w input=tools/wmutate_lib.w output=bin/wmutate
# wbuild: step="bin/wv2 tools/wmutate.w -o bin/wmutate"
# wbuild: target=mutate_test tag=tests dep=wv2 dep=wmutate dep=wfixture data=tests/mutate/variants.txt data=compiler/ data=grammar/ data=code_generator/ data=lib/ data=structures/ data=tests/
# wbuild: step="bin/wmutate -j 4" expect_stdout=" 0 survived, 0 errors" timeout=1800000
# wbuild: target=wmutate_test tag=tests dep=wv2 dep=wmutate dep=wcoverage data=tests/mutate/toy/ data=tests/mutate/nightly.txt
# wbuild: step="bin/wmutate --root tests/mutate/toy --tools bin --work bin/wmutate_toy --variants tests/mutate/toy/variants.txt --list" expect_stdout="toy-killed" expect_stdout="toy-survives" expect_stdout="toy-drifted" expect_stdout="the comparison in toy_max"
# wbuild: step="bin/wmutate --root tests/mutate/toy --tools bin --work bin/wmutate_toy --variants tests/mutate/toy/variants.txt" expect_status=1 expect_stdout="KILLED toy-killed" expect_stdout="KILLED toy-build-breaks" expect_stdout="SURVIVED toy-survives: all 1 checks still pass with the edit in toy.w" expect_stdout="ERROR toy-drifted: the 'find:' text occurs 0 times in toy.w, expected exactly once: the code changed, update the variant" expect_stdout="ERROR toy-ambiguous: the 'find:' text occurs 2 times in toy.w" expect_stdout="ERROR toy-vacuous: on the unedited tree 'bin/toy_check clamp_high' exited 0, expected 1" expect_stdout="ERROR toy-hangs: 'bin/toy_check spin' timed out after 4000 ms" expect_stdout="ERROR toy-bad-edit: setup 'bin/wv2 toy_check.w -o bin/toy_check' exited 1, expected 0 on the edited tree" expect_stdout="ERROR toy-build-error: the edited compiler does not build" expect_stdout="wmutate: 9 variants: 2 killed, 1 survived, 6 errors"
# wbuild: step="bin/wmutate --root tests/mutate/toy --tools bin --work bin/wmutate_toy --variants tests/mutate/toy/variants.txt --only toy-killed,toy-build-breaks -v" expect_stdout="KILLED toy-killed by 'bin/toy_check max': exited 1, expected 0" expect_stdout="KILLED toy-build-breaks by the build" expect_stdout="wmutate: 2 variants: 2 killed, 0 survived, 0 errors" reject_stdout="toy-survives"
# wbuild: step="env W_COVERAGE_COMPILER=/bin/true W_COVERAGE_COMPILER_64=/bin/true bin/wmutate --root tests/mutate/toy --tools bin --work bin/wmutate_toy --variants tests/mutate/toy/variants.txt --only toy-killed" expect_stdout="KILLED toy-killed"
# wbuild: step="bin/wmutate --root tests/mutate/toy --tools bin --work bin/wmutate_toy --variants tests/mutate/toy/variants.txt --only no-such-variant" expect_status=2 expect_stderr="wmutate: no variant named 'no-such-variant'"
# wbuild: step="bin/wmutate auto --root tests/mutate/toy --tools bin --work bin/wmutate_toy --files toy.w --sample 100 --seed 7 --test toy_check.w --report bin/wmutate_toy_report.txt" expect_stdout="from: covered lines" expect_stdout="mutants: 5 (3 killed, 2 survived, 0 timed out, 0 did not build)" expect_stdout="SURVIVED toy.w:16 [rel]" expect_stdout="  + if (v <= lo): return lo" expect_stdout="KILLED toy.w:17 [guard]" reject_stdout="toy.w:2" reject_stdout="toy.w:3"
# wbuild: step="bin/wmutate auto --root tests/mutate/toy --tools bin --work bin/wmutate_toy --files toy.w --sample 100 --seed 7 --test toy_check.w --report bin/wmutate_toy_report2.txt"
# wbuild: step="cmp bin/wmutate_toy_report.txt bin/wmutate_toy_report2.txt"
# wbuild: step="bin/wmutate auto --root tests/mutate/toy --tools bin --work bin/wmutate_toy --files toy.w --sample 3 --seed 7 --all-lines --ops guard,return --check 'bin/wv2 toy_check.w -o bin/toy_check' --check 'bin/toy_check'" expect_stdout="from: all lines (no coverage)" expect_stdout="mutants: 3 ("
# wbuild: step="bin/wmutate auto --root tests/mutate/toy --tools bin --work bin/wmutate_toy --files toy.w --all-lines --ops arith --timeout 5000 --check 'bin/wv2 --overflow=wrap toy_check.w -o bin/toy_check' --check 'bin/toy_check spin'" expect_stdout="TIMEOUT toy.w:27 [arith] i = i + 1  ->  i = i - 1" expect_stdout="1 timed out"
# wbuild: step="bin/wmutate auto --root tests/mutate/toy --tools bin --work bin/wmutate_toy --files toy.w --test toy_fails.w" expect_status=2 expect_stderr="wmutate: on the unedited tree 'bin/wmutate_test_0' exited 3, expected 0"
# wbuild: step="bin/wmutate sites --root tests/mutate/toy --files ops.w" expect_stdout="ops.w:11 [guard] if (text[0] == '<'): return 1  ->  if (0): return 1" expect_stdout="ops.w:19 [arith] return a - negative  ->  return a + negative" reject_stdout="ops.w:6 " reject_stdout="ops.w:10 " reject_stdout="ops.w:12 " reject_stdout="ops.w:13 [arith]" reject_stdout="ops.w:18 [arith]" reject_stdout="ops.w:24 " reject_stdout="ops.w:29 [guard]"
# wbuild: step="bin/wmutate nightly --list" expect_stdout="0\tsafe\t--build compiler --files compiler/safe.w"
/*
wmutate: must-break edits (unit T3 of docs/projects/rattle_gap_plan.md;
the manual is docs/projects/mutation_testing.md).

A test suite is evidence only if breaking the code breaks a test. This
tool breaks the code on purpose, in a scratch copy, and says which
breaks nothing noticed.

	bin/wmutate [options]              the curated variants
	bin/wmutate auto [options]         sampled operator flips: a report
	bin/wmutate sites --files LIST     every edit auto could make
	bin/wmutate nightly [--slice N]    auto on one slice of
	                                   tests/mutate/nightly.txt

Curated mode reads tests/mutate/variants.txt (--variants FILE). Each
variant names a file, the exact text to edit (it must occur exactly
once: an edit whose text is gone is an error, not a skip), what the
text becomes, and the checks that must then fail. tools/wmutate_lib.w
documents the file's keys. One line per variant:

	KILLED name                 a check failed on the edited tree
	SURVIVED name: ...          every check still passed: the rule the
	                            edit removed is untested
	ERROR name: ...             the variant could not be judged: its
	                            text drifted, a check fails without the
	                            edit, the edited compiler does not
	                            build, a setup step or a deadline failed

then 'wmutate: N variants: K killed, S survived, E errors'. Exit status
0 when every variant was killed, 1 when one survived or errored, 2 for
a usage problem.

	--variants FILE     the variants file (default tests/mutate/variants.txt
	                    under the root)
	--list              print 'name<TAB>file<TAB>rule' and exit
	--only NAME[,NAME]  run just these (repeatable)
	--no-baseline       skip running each check on the unedited tree
	-v                  say which check killed each variant

Automatic mode picks --sample lines that the checks execute, applies one
edit from a small operator table to each (tools/wmutate_lib.w,
wm_line_sites), and reports the edits no check noticed. It is a report:
the exit status is 0 whatever survived, 2 when the run could not be made
(a check that fails on the unedited tree, no coverage).

	--files LIST        files to mutate, comma-separated; a '*' in the
	                    last path component matches within its directory
	--sample N          how many lines to edit (default 20)
	--seed S            the picks depend only on this, the files and the
	                    coverage (default 1)
	--test FILE         compile FILE and run it; repeatable
	--check 'COMMAND'   a command that must exit 0; repeatable
	--target NAME       every step of a build-manifest target; repeatable
	--targets           the *_test targets 'bin/wtest changed' selects
	                    for the files (--max-targets N, default 12)
	--build compiler    rebuild bin/wv2 from each edited tree first (for
	                    files of the compiler)
	--lcov FILE         covered lines from this lcov file instead of
	                    measuring them with --coverage builds
	--all-lines         no coverage: any line with an operator
	--ops LIST          only these operators: eq, rel, logic, arith,
	                    literal, return, guard
	--timeout MS        per command (default: ten times the unedited
	                    run, at least 60 s)
	--report FILE       also write the report there

Nightly mode runs the automatic mode with the options of one line of
tests/mutate/nightly.txt (--slices FILE), chosen by the day number, so
a scheduled job walks the list (wm_nightly_words below). --list prints
the slices, --slice N picks one, --report FILE is as above; -j and the
other common options may be given on either line.

Both modes:

	--root DIR          the tree to edit (default: the current directory)
	--tools DIR         where the built bin/wv2, bin/wcoverage, ... are
	                    (default: bin under the root)
	--work DIR          scratch space (default: wmutate_work under --tools)
	-j N                parallel variants (default 2)
	--keep              leave the scratch trees for inspection

Every variant or mutant gets its own scratch tree under the work
directory: symlinks to the real tree, with real files only where the
edit is. Nothing is written to the real tree. Commands run there with
no shell and are killed, with their children, at their deadline.
*/
import lib.lib
import lib.args
import tools.wmutate_lib


void wm_usage():
	wm_err(c"usage: wmutate [--variants FILE] [--list] [--only NAME] [--no-baseline] [-v] [common]\n")
	wm_err(c"       wmutate auto --files LIST [--sample N] [--seed S] [--test FILE] [--check CMD]\n")
	wm_err(c"                    [--target NAME] [--targets] [--build compiler] [--lcov FILE]\n")
	wm_err(c"                    [--all-lines] [--ops LIST] [--timeout MS] [--report FILE] [common]\n")
	wm_err(c"       wmutate sites --files LIST | wmutate nightly [--slice N] [--slices FILE] [--list]\n")
	wm_err(c"       common: [--root DIR] [--tools DIR] [--work DIR] [-j N] [--keep]\n")
	exit(2)


# --files entries: plain paths, or DIR/PATTERN with '*' in PATTERN.
int wm_glob_match(char* pattern, char* name):
	if (pattern[0] == 0): return name[0] == 0
	if (pattern[0] == '*'):
		if (wm_glob_match(pattern + 1, name)): return 1
		if (name[0] == 0): return 0
		return wm_glob_match(pattern, name + 1)
	if (pattern[0] != name[0]): return 0
	return wm_glob_match(pattern + 1, name + 1)


void wm_add_files(char* value):
	for char* entry in split(value, ','):
		if (entry[0] == 0): continue
		if (index_of(entry, c"*") < 0):
			if (path_exists(path_join(wm_root, entry)) == 0): wm_die(wm_cat(c"no file ", entry))
			wm_auto_files.push(entry)
			continue
		char* dir = path_dirname(entry)
		char* pattern = path_basename(entry)
		list[char*] names = dir_names(path_join(wm_root, dir))
		if (names == 0): wm_die(wm_cat(c"cannot list ", dir))
		int matched = 0
		for char* name in names:
			if (wm_glob_match(pattern, name)):
				wm_auto_files.push(path_join(dir, name))
				matched = matched + 1
		if (matched == 0): wm_die(wm_cat(c"no file matches ", entry))


/* 'wmutate nightly': one slice of tests/mutate/nightly.txt per run.
Each line of that file is "name: <auto options>"; blank lines and '#'
lines are skipped. The slice is the day number (days since 1970, or
--slice N) modulo the count, and the seed is the number of times the
list has gone round, so every visit to a slice samples other lines and
a given day's run can be repeated with --slice. Returns the words of
the automatic run to make; with --list it prints the slices and exits. */
list[char*] wm_nightly_words(char* path, int slice, int list_only, char* report_path):
	char* text = file_read_text(path)
	if (text == 0): wm_die(wm_cat(c"cannot read ", path))
	list[char*] names = new list[char*]
	list[char*] options = new list[char*]
	for char* line in wm_lines(text):
		if ((line[0] == 0) || (line[0] == '#')): continue
		int colon = index_of(line, c":")
		if (colon <= 0): wm_die(wm_cat(path, c": expected 'name: options', got: ", line))
		names.push(str_copy_range(line, 0, colon))
		options.push(strip(line + colon + 1))
	if (names.length == 0): wm_die(wm_cat(path, c" lists no slice"))
	if (list_only):
		for k in range(names.length): wm_out(wm_cat(itoa(k), c"\t", names[k], c"\t", options[k], c"\n"))
		exit(0)
	if (slice < 0):
		int* now = cast(int*, malloc(2 * __word_size__))
		clock_gettime(0, now)
		slice = load_word(cast(char*, now)) / 86400
	int pick = slice % names.length
	int round = slice / names.length
	wm_err(wm_cat(c"wmutate: nightly slice ", itoa(pick), c" of ", itoa(names.length), c" (", names[pick], c"), seed ", itoa(round), c"\n"))
	list[char*] words = new list[char*]
	words.push(c"auto")
	for char* word in wm_split_command(options[pick]): words.push(word)
	words.push(c"--seed")
	words.push(itoa(round))
	if (report_path != 0):
		words.push(c"--report")
		words.push(report_path)
	return words


# One invocation with its words already split: main's, or a slice of
# the nightly list.
int wm_run(list[char*] words):
	int argc = words.length
	int auto = 0
	char* root = c"."
	char* tools = 0
	char* work = 0
	char* variants_path = 0
	int list_only = 0
	list[char*] only = new list[char*]
	list[char*] files = new list[char*]
	list[char*] tests = new list[char*]
	list[char*] checks = new list[char*]
	list[char*] targets = new list[char*]
	int use_wtest = 0
	int max_targets = 12
	int sample = 20
	int seed = 1
	char* lcov_path = 0
	int all_lines = 0
	char* report_path = 0
	int sites = 0
	int nightly = 0
	int slice = 0 - 1
	char* slices_path = 0
	int i = 0
	if ((argc > 0) && (strcmp(words[0], c"auto") == 0)):
		auto = 1
		i = 1
	if ((argc > 0) && (strcmp(words[0], c"sites") == 0)):
		sites = 1
		i = 1
	if ((argc > 0) && (strcmp(words[0], c"nightly") == 0)):
		nightly = 1
		i = 1
	while (i < argc):
		char* arg = words[i]
		char* value = 0
		if (i + 1 < argc): value = words[i + 1]
		i = i + 1
		if (strcmp(arg, c"--list") == 0): list_only = 1
		else if (strcmp(arg, c"--keep") == 0): wm_keep = 1
		else if (strcmp(arg, c"-v") == 0): wm_verbose = 1
		else if (strcmp(arg, c"--no-baseline") == 0): wm_curated_no_baseline = 1
		else if (strcmp(arg, c"--targets") == 0): use_wtest = 1
		else if (strcmp(arg, c"--all-lines") == 0): all_lines = 1
		else:
			if (value == 0): wm_usage()
			i = i + 1
			if (strcmp(arg, c"--root") == 0): root = value
			else if (strcmp(arg, c"--tools") == 0): tools = value
			else if (strcmp(arg, c"--work") == 0): work = value
			else if (strcmp(arg, c"-j") == 0): wm_jobs = atoi(value)
			else if (strcmp(arg, c"--variants") == 0): variants_path = value
			else if (strcmp(arg, c"--only") == 0):
				for char* name in split(value, ','):
					if (name[0] != 0): only.push(name)
			else if (strcmp(arg, c"--files") == 0): files.push(value)
			else if (strcmp(arg, c"--test") == 0): tests.push(value)
			else if (strcmp(arg, c"--check") == 0): checks.push(value)
			else if (strcmp(arg, c"--target") == 0): targets.push(value)
			else if (strcmp(arg, c"--max-targets") == 0): max_targets = atoi(value)
			else if (strcmp(arg, c"--sample") == 0): sample = atoi(value)
			else if (strcmp(arg, c"--seed") == 0): seed = atoi(value)
			else if (strcmp(arg, c"--slice") == 0): slice = atoi(value)
			else if (strcmp(arg, c"--slices") == 0): slices_path = value
			else if (strcmp(arg, c"--lcov") == 0): lcov_path = wm_abspath(value)
			else if (strcmp(arg, c"--report") == 0): report_path = wm_abspath(value)
			else if (strcmp(arg, c"--timeout") == 0): wm_auto_timeout_ms = atoi(value)
			else if (strcmp(arg, c"--ops") == 0):
				wm_ops = new list[char*]
				for char* op in split(value, ','):
					if (wm_list_has(split(c"eq rel logic arith literal return guard", ' '), op) == 0): wm_die(wm_cat(c"unknown operator '", op, c"'"))
					wm_ops.push(op)
			else if (strcmp(arg, c"--build") == 0):
				if (strcmp(value, c"compiler") != 0): wm_die(c"--build takes 'compiler'")
				wm_auto_build_compiler = 1
			else: wm_usage()
	if (wm_jobs < 1): wm_jobs = 1
	# Relative arguments mean the caller's directory; everything after
	# this runs from the root.
	if (wm_root == 0):
		wm_root = wm_abspath(root)
		if (tools == 0): wm_tools = path_join(wm_root, c"bin")
		else: wm_tools = wm_abspath(tools)
		if (work == 0): wm_work = path_join(wm_tools, c"wmutate_work")
		else: wm_work = wm_abspath(work)
		if (variants_path != 0): variants_path = wm_abspath(variants_path)
		if (slices_path != 0): slices_path = wm_abspath(slices_path)
		if (chdir(wm_root) < 0): wm_die(wm_cat(c"cannot enter ", wm_root))
	if (nightly):
		if (slices_path == 0): slices_path = path_join(wm_root, c"tests/mutate/nightly.txt")
		return wm_run(wm_nightly_words(slices_path, slice, list_only, report_path))
	if (sites):
		wm_auto_files = new list[char*]
		for char* value in files: wm_add_files(value)
		for char* file in wm_auto_files: wm_print_sites(file)
		return 0
	if (auto == 0):
		if (variants_path == 0): variants_path = path_join(wm_root, c"tests/mutate/variants.txt")
		list[wm_variant*] variants = wm_parse_variants(variants_path)
		for char* name in only:
			int known = 0
			for wm_variant* v in variants:
				if (strcmp(v.name, name) == 0): known = 1
			if (known == 0): wm_die(wm_cat(c"no variant named '", name, c"'"))
		list[wm_variant*] selected = new list[wm_variant*]
		for wm_variant* v in variants:
			if ((only.length == 0) || wm_list_has(only, v.name)): selected.push(v)
		if (list_only):
			for wm_variant* v in selected:
				wm_out(wm_cat(v.name, c"\t", v.edits[0].file, c"\t", v.rule, c"\n"))
			return 0
		if (path_exists(path_join(wm_tools, c"wv2")) == 0): wm_die(wm_cat(c"no wv2 in ", wm_tools, c": build the tree first"))
		dir_remove_all(wm_work)
		wm_mkdirs(wm_work)
		int status = wm_curated_run(selected)
		if (wm_keep == 0): dir_remove_all(wm_work)
		return status
	wm_auto_files = new list[char*]
	wm_auto_commands = new list[wm_cmd*]
	wm_auto_env = new list[char*]
	for char* value in files: wm_add_files(value)
	if (wm_auto_files.length == 0): wm_die(c"auto needs --files")
	if (sample < 1): wm_die(c"--sample takes a positive count")
	if (path_exists(path_join(wm_tools, c"wv2")) == 0): wm_die(wm_cat(c"no wv2 in ", wm_tools, c": build the tree first"))
	for k in range(tests.length):
		char* binary = wm_cat(c"bin/wmutate_test_", itoa(k))
		wm_auto_commands.push(wm_cmd_from_line(wm_cat(c"bin/wv2 ", tests[k], c" -o ", binary), 0))
		wm_auto_commands.push(wm_cmd_from_line(binary, 0))
	for char* line in checks: wm_auto_commands.push(wm_cmd_from_line(line, 0))
	if (use_wtest):
		for char* name in wm_wtest_targets(max_targets): targets.push(name)
	if (targets.length > 0):
		manifest* m = wm_manifest()
		for char* name in targets: wm_auto_add_target(m, name)
	if (wm_auto_commands.length == 0): wm_die(c"auto needs a check: --test, --check, --target or --targets")
	dir_remove_all(wm_work)
	wm_mkdirs(wm_work)
	char* report = wm_auto_run(sample, seed, lcov_path, all_lines)
	wm_out(report)
	if (report_path != 0):
		if (file_write_text(report_path, report) == 0): wm_die(wm_cat(c"cannot write ", report_path))
	if (wm_keep == 0): dir_remove_all(wm_work)
	return 0


int main(int argc, int argv):
	args_init(argc, argv)
	list[char*] words = new list[char*]
	for i in range(1, argc): words.push(args_get(i))
	return wm_run(words)
