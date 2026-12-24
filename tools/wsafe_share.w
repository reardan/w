# wbuild: binary=wsafe_share
# wbuild: target=safe_share tag=tests dep=wsafe_share dep=wv2
# wbuild: step="bin/wsafe_share" expect_stdout="Checked share"
/*
wsafe_share: reports how much of the tree is compiled under --safe.

	bin/wsafe_share [--files] [--compiler <path>]

Prints a Markdown summary: the sources some build target compiles or
checks with --safe, their code lines, their unsafe: blocks, and the
blocks per thousand lines, split into libraries and tools against tests
and fixtures. --files adds one row per counted file with a target that
checks it. The output is short enough for a CI job summary:

	bin/wsafe_share >> "$GITHUB_STEP_SUMMARY"

It generates the build manifest in memory, as bin/wexec does, and asks
<path> (bin/wv2 unless --compiler names another) for each root's import
closure, so run it from the repository root after ./wbuild build. What
counts as checked is defined in tools/wsafe_share_lib.w and
docs/projects/safe_mode_adoption.md ("Checked share"). The report is
informational: the exit status is nonzero only when the manifest or
compiler/safe_runtime.w cannot be read.
*/
import lib.lib
import lib.file
import tools.wbuildgen_lib
import tools.wsafe_share_lib


int main(int argc, char** argv):
	int list_files = 0
	char* compiler = c"bin/wv2"
	int i = 1
	while (i < argc):
		if (strcmp(argv[i], c"--files") == 0): list_files = 1
		else if ((strcmp(argv[i], c"--compiler") == 0) && (i + 1 < argc)):
			i = i + 1
			compiler = argv[i]
		else:
			print_error(c"usage: wsafe_share [--files] [--compiler <path>]\n")
			return 2
		i = i + 1
	char* manifest = wbg_generate(c"build.base.json", 1)
	if (manifest == 0): return 1
	char* runtime = file_read_text(c"compiler/safe_runtime.w")
	if (runtime == 0):
		print_error(c"wsafe_share: cannot read compiler/safe_runtime.w\n")
		return 1
	share_report* report = share_measure(manifest, runtime, compiler)
	if (report == 0):
		print_error(c"wsafe_share: the generated manifest has no targets\n")
		return 1
	char* text = share_render(report, list_files)
	print(text)
	return 0
