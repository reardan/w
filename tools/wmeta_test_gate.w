/*
The import half of the test hygiene gate (docs/testing.md, "Tests
cannot change the product"), run by `wmeta check` for every package it
loads.

Importing lib.testing gives a program the test runner's main() and
registers every zero-argument test_* function in it. A product module
that imports lib.testing, directly or through another module, turns
every program that imports it into a test runner. So:

	A source file that reaches lib.testing through its imports must be
	a test (its name ends in "_test.w"), a fixture (its path contains
	"fixture") or a test-support module (its file is named
	"testing.w").

A support module that imports lib.testing is itself such a file, so a
product module that imports it breaks the rule too, and the message
names the import that leads there.

The check is textual: it reads every .w file under the package
directory (skipping the top-level bin/ and dot directories), takes the
`import a.b.c` lines that start in column 0 outside a block comment,
and resolves a.b.c to a/b/c.w under the package directory. It never
runs the compiler, so it sees every file, including ones no build
target compiles. An import that names no file under the package
directory (a module of another package, an __arch__ path) is not
followed; `import lib.testing` itself is recognised by name.

The deliberately wrong trees this rule is tested on live under
tests/metadata/gate_fixture_*: "fixture" in their path keeps them out of
the repository's own check, and inside each of them the paths are
relative to that package, so the rule applies in full.
*/
import lib.lib
import lib.dir
import lib.file
import lib.path
import lib.wmeta
import structures.string


struct wmeta_gate_file:
	char* path           # relative to the package directory
	list[char*] imports  # the dotted names of its import lines
	char* through        # the import that reaches lib.testing, or 0


int wmeta_gate_contains(char* text, char* word):
	int word_length = strlen(word)
	int i = 0
	while (text[i] != 0):
		int j = 0
		while ((j < word_length) && (text[i + j] == word[j])): j = j + 1
		if (j == word_length): return 1
		i = i + 1
	return 0


# May this file reach lib.testing?
int wmeta_gate_allowed(char* path):
	if (ends_with(path, c"_test.w")): return 1
	if (wmeta_gate_contains(path, c"fixture")): return 1
	char* base = path_basename(path)
	int support = strcmp(base, c"testing.w") == 0
	free(base)
	return support


# Collect the .w files under dir (rel is dir's path from the package
# directory, "" at the top).
void wmeta_gate_walk(char* dir, char* rel, list[char*] out):
	list[dir_entry*] entries = dir_read(dir)
	if (entries == 0): return
	for dir_entry* e in entries:
		char* child = path_join(dir, e.name)
		char* child_rel = strclone(e.name)
		if (rel[0] != 0):
			free(child_rel)
			child_rel = path_join(rel, e.name)
		int keep = 0
		if (e.kind == DIR_KIND_DIR):
			int skip = e.name[0] == '.'
			if ((rel[0] == 0) && (strcmp(e.name, c"bin") == 0)): skip = 1
			if (skip == 0): wmeta_gate_walk(child, child_rel, out)
		elif ((e.kind == DIR_KIND_FILE) && ends_with(e.name, c".w")):
			out.push(child_rel)
			keep = 1
		free(child)
		if (keep == 0): free(child_rel)
	dir_entries_free(entries)


# The dotted module names of text's import lines.
list[char*] wmeta_gate_imports(char* text):
	list[char*] imports = new list[char*]
	int in_block = 0
	int i = 0
	while (text[i] != 0):
		int start = i
		while ((text[i] != 0) && (text[i] != 10)): i = i + 1
		int end = i
		if (text[i] == 10): i = i + 1
		int first = start
		while ((first < end) && ((text[first] == ' ') || (text[first] == 9))): first = first + 1
		int opens = 0
		int closes = 0
		int k = first
		while (k + 1 < end):
			if ((text[k] == '/') && (text[k + 1] == '*') && (k == first)): opens = 1
			if ((text[k] == '*') && (text[k + 1] == '/')): closes = 1
			k = k + 1
		if (in_block):
			if (closes): in_block = 0
		elif (opens):
			if (closes == 0): in_block = 1
		elif ((end - start > 7) && starts_with(&text[start], c"import ")):
			int name_start = start + 7
			int name_end = name_start
			while ((name_end < end) && (text[name_end] != ' ') && (text[name_end] != 9) && (text[name_end] != 13) && (text[name_end] != '#')):
				name_end = name_end + 1
			if (name_end > name_start):
				char* name = cast(char*, malloc(name_end - name_start + 1))
				for c in range(name_end - name_start): name[c] = text[name_start + c]
				name[name_end - name_start] = 0
				imports.push(name)
	return imports


# a.b.c -> a/b/c.w
char* wmeta_gate_module_file(char* module):
	char* path = wmeta_module_path(module)
	char* with_ext = strjoin(path, c".w")
	free(path)
	return with_ext


void wmeta_gate_report(wmeta_check* check, wmeta_package* pkg, wmeta_gate_file* f):
	string_builder* s = string_new()
	string_append(s, f.path)
	if (strcmp(f.through, c"lib.testing") == 0): string_append(s, c" imports lib.testing")
	else:
		string_append(s, c" imports ")
		string_append(s, f.through)
		string_append(s, c", which reaches lib.testing,")
	string_append(s, c" but is not a '_test.w' file, a fixture or a 'testing.w' support module")
	wmeta_check_error(check, pkg.meta_path, s.data)
	string_free(s)


# Run the rule over one package's tree. Returns the number of .w files
# read.
int wmeta_test_gate_package(wmeta_check* check, wmeta_package* pkg):
	list[char*] paths = new list[char*]
	wmeta_gate_walk(pkg.dir, c"", paths)
	list[wmeta_gate_file*] files = new list[wmeta_gate_file*]
	map[char*, int] index = new map[char*, int]
	for char* path in paths:
		char* full = path_join(pkg.dir, path)
		char* text = file_read_text(full)
		free(full)
		wmeta_gate_file* f = new wmeta_gate_file()
		f.path = path
		f.through = 0
		if (text != 0):
			f.imports = wmeta_gate_imports(text)
			free(text)
		else: f.imports = new list[char*]
		for char* module in f.imports:
			if (strcmp(module, c"lib.testing") == 0): f.through = module
		index[path] = files.length
		files.push(f)
	# Spread "reaches lib.testing" backwards along the import edges until
	# nothing changes.
	int changed = 1
	while (changed):
		changed = 0
		for wmeta_gate_file* f in files:
			if (f.through == 0):
				for char* module in f.imports:
					if (f.through == 0):
						char* target = wmeta_gate_module_file(module)
						if (target in index):
							wmeta_gate_file* imported = files[index[target]]
							if (imported.through != 0):
								f.through = module
								changed = 1
						free(target)
	for wmeta_gate_file* f in files:
		if ((f.through != 0) && (wmeta_gate_allowed(f.path) == 0)): wmeta_gate_report(check, pkg, f)
	return files.length


# Entry point for tools/wmeta.w: every package the check loaded.
int wmeta_test_gate(wmeta_check* check):
	int files = 0
	for wmeta_package* pkg in check.packages: files = files + wmeta_test_gate_package(check, pkg)
	return files
