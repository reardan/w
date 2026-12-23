# wbuild: x64 timeout=600000 deps=tests/safe_repl_thread_stop_fixture.w
# Safe-mode REPL: a 'debugger' stop in a thread an entry started parks the
# thread instead of ending the process (#878). The main thread, which owns
# the prompt and stdin, is told at the next prompt, inspects the stopped
# thread read-only at its frame (:thread), and resumes it (:resume). The
# three acceptance cases: inspect-and-resume with the process surviving,
# :reset while a thread is parked, and :quit while a thread is parked.
# Runs under W_DEBUG_ALLOC, so a double free or use-after-free around the
# parked thread's storage faults the session. The x64 twin drives a 64-bit
# REPL.
import lib.testing
import lib.process
import lib.file
import lib.env
import lib.str


char* stop_repl_binary


process_result* stop_repl_exec(char** args, char* input):
	spawn_options* opts = spawn_options_new()
	opts.env = env_copy_with(env_current(), c"W_DEBUG_ALLOC", c"1")
	process_result* result = process_run(args[0], args, opts, input, 300000)
	assert1(result != 0)
	return result


char* stop_repl_build():
	if (stop_repl_binary != 0): return stop_repl_binary
	char* name = strjoin(c"bin/safe_repl_thread_stop_repl", itoa(__word_size__ * 8))
	stop_repl_binary = name
	char** args = strv_new(5)
	strv_set(args, 0, c"bin/wv2")
	int at = 1
	if (__word_size__ == 8):
		strv_set(args, 1, c"x64")
		at = 2
	strv_set(args, at, c"repl.w")
	strv_set(args, at + 1, c"-o")
	strv_set(args, at + 2, stop_repl_binary)
	process_result* built = process_run(args[0], args, 0, 0, 600000)
	assert1(built != 0)
	if (built.status != 0): println(built.stderr_text)
	assert_equal(0, built.status)
	process_result_free(built)
	free(cast(void*, args))
	return stop_repl_binary


# Once, in the runner (docs/testing.md, "Setup and teardown for a whole
# file"): every test drives this binary, and under isolation each would
# build it again in its own process.
void testing_file_setup():
	stop_repl_build()


process_result* stop_repl_run(char* input):
	char** args = strv_new(4)
	strv_set(args, 0, stop_repl_build())
	strv_set(args, 1, c"--no_main")
	strv_set(args, 2, c"tests/safe_repl_thread_stop_fixture.w")
	process_result* result = stop_repl_exec(args, input)
	free(cast(void*, args))
	return result


# Each needle occurs in text, in this order.
void stop_repl_expect_order(char* text, list[char*] needles):
	int at = 0
	for i in range(needles.length):
		int found = index_of(text + at, needles[i])
		if (found < 0):
			print(c"missing in order: ")
			println(needles[i])
			println(text)
		assert1(found >= 0)
		at = at + found + strlen(needles[i])


list[char*] stop_repl_lines(char* a, char* b, char* c, char* d):
	list[char*] lines = new list[char*]
	if (a != 0): lines.push(a)
	if (b != 0): lines.push(b)
	if (c != 0): lines.push(c)
	if (d != 0): lines.push(d)
	return lines


# Acceptance (a): stop in a REPL-entry thread, inspect read-only, resume,
# and the process survives to join the thread. `job` is the stopped
# thread's checked owned argument (5), read read-only at its frame;
# `doubled` is its plain local (5*2 = 10); after resume it returns 10 + 1.
void test_stop_inspect_resume():
	process_result* r = stop_repl_run(c"optown WSafeThread* t = stop_start(5)\n:thread\njob.amount\ndoubled\n:resume\nstop_finish(t)\n:quit\n")
	assert_equal(0, r.status)
	stop_repl_expect_order(r.stdout_text, stop_repl_lines(c"= 5", c"= 10", c"thread resumed", c"11"))
	assert_lacks(r.stdout_text, c"only the main thread can stop")
	assert_lacks(r.stdout_text, c"memory_debug")
	assert_lacks(r.stderr_text, c"error")
	process_result_free(r)


# :threads lists the parked thread, and :resume continues it without ever
# entering the inspect sub-prompt.
void test_threads_list_and_bare_resume():
	process_result* r = stop_repl_run(c"optown WSafeThread* t = stop_start(6)\n:thread\n:end\n:threads\n:resume\nstop_finish(t)\n:quit\n")
	assert_equal(0, r.status)
	stop_repl_expect_order(r.stdout_text, stop_repl_lines(c"stopped", c"thread resumed", c"13", 0))
	assert_lacks(r.stderr_text, c"error")
	process_result_free(r)


# Acceptance (b): :reset while a thread is parked. The reset releases and
# joins the parked thread before rolling the session back, so no storage it
# references is freed under it; the session continues afterward.
void test_reset_while_parked():
	process_result* r = stop_repl_run(c"optown WSafeThread* t = stop_start(7)\n:thread\ndoubled\n:end\n:reset\n100 + 11\n:quit\n")
	assert_equal(0, r.status)
	stop_repl_expect_order(r.stdout_text, stop_repl_lines(c"= 14", c"session reset to its startup state", c"111", 0))
	assert_lacks(r.stdout_text, c"memory_debug")
	assert_lacks(r.stderr_text, c"error")
	process_result_free(r)


# Acceptance (c): :quit (session end) while a thread is parked. Session end
# releases and joins the parked thread rather than deadlocking the join or
# ending the process early; the REPL exits cleanly.
void test_quit_while_parked():
	process_result* r = stop_repl_run(c"optown WSafeThread* t = stop_start(9)\n:thread\ndoubled\n:end\n:quit\n")
	assert_equal(0, r.status)
	stop_repl_expect_order(r.stdout_text, stop_repl_lines(c"= 18", 0, 0, 0))
	assert_lacks(r.stdout_text, c"memory_debug")
	assert_lacks(r.stderr_text, c"error")
	process_result_free(r)
