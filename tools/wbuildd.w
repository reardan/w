# wbuild: binary=wbuildd staged
/*
wbuildd: the persistent build/check daemon (issue #231,
docs/projects/wbuildd.md -- stage 2: the read-only milestone plus the
build RPC and auto-start of issue #483).

One binary is both the daemon and its thin client:

  bin/wbuildd [--socket P] [--no-daemon | --require-daemon] <command> ...

  serve    run the daemon in the foreground (Ctrl-C / 'stop' ends it)
  start    spawn 'serve' detached, wait until it answers, print its pid
  stop     ask a running daemon to shut down (no-op when none runs)
  status   print the running daemon's counters ('--json' for the raw
           RPC result); exits 1 when no daemon answers

  check    ...  == bin/wv2 check ...      (e.g. check --json file.w)
  deps     ...  == bin/wv2 deps ...
  symbols  ...  == bin/wv2 symbols ...
  defhash  ...  == bin/wv2 defhash ...
  changed  ...  == bin/wtest changed ...  (stdin path list included)
  build    ...  == bin/wexec ...          (targets, --keep-going, -j, -f)

  watch TARGET...        run the targets, then again on each save of a
                         file their cache keys read
  watch --changed        on each save, run what bin/wtest changed selects
                         for the saved files
  watch --check FILE...  on each save in FILE's import closure, print
                         'check --json FILE' and a terminator record

The query commands print exactly the one-shot command's stdout,
stderr and exit status. They try the daemon first and fall back to
exec'ing the one-shot command whenever no daemon answers (no socket,
connection refused, a malformed or error response, a different working
directory) -- the §2.6 invariant: deleting the socket and killing the
daemon is equivalent to it never having existed. WBUILDD=0 (or
--no-daemon) skips the daemon outright; --require-daemon turns a
fallback into an error (exit 2), which is how tests/wbuildd_test.w
proves a response really came from the daemon.

Auto-start (§2.2): when no daemon answers, a client command first
spawns one ('serve --detach', logging to bin/.wbuildd.log, or to
<socket>.log for a --socket other than the default) and retries the
connection before it falls back; nothing extra is printed, so the
output is still exactly the one-shot command's. An auto-started daemon
exits after WBUILDD_IDLE_TIMEOUT_MS (default one hour) without a
request, and runs no test_changed prewarm when WBUILDD_PREWARM=0.
Only a working directory holding build.base.json (a checkout root)
auto-starts one; --no-autostart or WBUILDD_AUTOSTART=0 turns it off.

The build command (the build RPC) does not re-run bin/wexec: the
executor is compiled into this binary (tools/wexec.w), and the daemon
forks a child that runs it in-process with the client's own stdin,
stdout and stderr (passed over the socket with SCM_RIGHTS,
lib/unix_fds.w), environment, umask and arguments. Output therefore
streams live, byte for byte what 'bin/wexec ARGS' prints, and the exit
status is the child's. The child starts from the daemon's warm state:
the generated default manifest, already parsed, and the content hashes
of every file an earlier build hashed (deps_file_hash, which backs the
import-closure checks of the deps-driven cache keys). Cache keys, stamps
and bin/.wexec_deps_cache are wexec's own, unchanged, so a daemon build
and a one-shot build agree on every hit. The client forwards SIGINT/
SIGTERM/SIGHUP to the build child, whose wexec termination handler
tears the build down as it would in a one-shot run.

Daemon side. A single-threaded lib/event_loop.w loop multiplexes
  - the unix-socket listener (lib/net.w socket_listen_unix_path),
    speaking JSON-RPC 2.0 over lib/framing.w Content-Length frames via
    lib/json_rpc.w (methods: check, deps, symbols, defhash,
    test_changed, affected, status, shutdown, and the long-lived build
    and watch);
  - one lib/inotify.w fd watching every directory of the tree (dot
    directories such as .git skipped; inotify is not recursive, so the
    walk adds one watch per directory and new directories are added as
    they appear);
  - timers for the test_changed prewarm and the re-check below, and
    the output pipes of a background re-check's compiler runs;
  - one report pipe per build in flight: the child writes the state it
    learned (new content hashes, a freshly generated manifest) there
    before it exits, and the daemon answers the client once it reads
    EOF and reaps the child.

Warm state, and how each piece is invalidated:

  check / deps / symbols / defhash: every answer (stdout, stderr, status) is
  memoized under its exact argument list together with the import
  closure of its root file -- 'bin/wv2 deps [arch] <root>', itself a
  memoized entry. A later request with the same arguments is answered
  from memory with no compiler run until inotify reports a change to a
  file in that closure. The closures form a retained module graph
  (compiler/module_graph.w): one node per file and one per answer, an
  answer depending on every file it read, so "which answers does this
  edit affect" is module_dependencies_invalidate over the edited
  paths. A .w file created, deleted or renamed, or a directory created,
  deleted or moved, affects only the answers that read a path there
  (or, for a new path P, read bin/P, the compiler's fallback search
  root that P would now shadow); every cached closure resolved each
  import at its first candidate, so nothing else can move. A C header
  (.h/.c) edited, a file in docs/diagnostics/ changed (the "explain"
  field of a check --json record says which explanations exist),
  bin/wv2 itself rebuilt or an inotify queue overflow still drops the
  whole memo. Requests whose closure cannot be pinned
  down (more than one root, an absolute, '..' or dot-directory path, a
  root whose deps run fails) are simply never cached, so they always
  run the compiler: correct, just not warm.

  re-check: an answer an edit invalidated is re-computed in the
  background (debounced, most recently used first, at most
  wbd_refresh_limit per burst, one at a time; 'serve --no-refresh' or
  WBUILDD_REFRESH=0 turns it off), so the agent's next query after a
  save is usually a memo hit. A refresh runs bin/wv2 exactly as a
  request would and stores the answer only if no event touched what it
  read while it ran. A request whose answer is being refreshed waits
  for that run instead of starting another. A miss that also needs its
  closure runs 'deps' alongside the request, so a re-check costs the
  longer of the two compiler runs, not their sum. 'bin/wbuildd affected
  PATH...' prints the memoized requests an edit to PATH would
  invalidate.

  defhash index (issue #485): the memoized 'defhash <path>' answers
  are a resident per-definition hash index. A .w file saved outside
  bin/ (IN_CLOSE_WRITE, or renamed into place) gets its 'bin/wv2 defhash
  <path>' answer re-computed in the background, behind every re-check
  of an answer a request used, so the index is current by the time
  'wtest changed --defhash' asks about the file. A test_changed request
  with --defhash writes the index to a scratch file and passes it to
  bin/wtest as '--defhash-index FILE'; wtest uses a record instead of
  running the compiler only while the file still has the content
  digest recorded with it, so the selection is byte-identical to the
  one-shot run's. --no-refresh turns the save-time rehash off with the
  rest of the re-check.

  test_changed: runs 'bin/wtest changed ...' per request, whose own
  bin/.wtest_deps_cache holds the import closures of every manifest
  root. The daemon keeps THAT cache warm: at startup and again
  (debounced) after any .w edit or compiler rebuild it runs
  'bin/wtest cache -f <manifest>' in the background, so the ~143s cold
  closure walk (wbuildd.md §1.2) is paid off the agent's critical
  path. A test_changed request that arrives while a prewarm runs waits
  for it (the cache file has one writer at a time). '--run' (which
  executes builds) is never served; the client runs it one-shot.

  build: the warm content hashes are dropped per path by inotify
  events (any path, bin/ included -- build outputs are inputs of later
  targets) and re-checked against each file's size, inode, mtime and
  ctime before every build, so a write inotify cannot see (an mmap
  write) still rehashes. A hash the child reports is kept only if no
  event touched that path after the fork. The warm manifest is dropped
  by any event outside bin/ (manifest generation reads sources,
  directives, sidecars and build.base.json there, never bin/).

Watch mode ('watch', above) keeps a client's request open and reruns
its targets, or re-checks its files, when inotify reports a save that
concerns them; the loop, its debounce and the rule for which saves count
are in the "watch mode" section below and in docs/projects/wbuildd.md.

Staleness (§2.2): compiler rebuilds are seen by inotify (bin/wv2,
bin/wtest) and clear the memo; when the daemon's own binary in bin/
(or bin/wexec, whose executor the build RPC must match) is replaced,
the daemon stops listening, finishes the builds in flight and exits,
and the next client auto-starts a fresh one. Requests carry a protocol
number the daemon must match.

Scope (docs/projects/wbuildd.md "Decisions"): Linux x86/x64 only;
darwin/win64/wasm keep the one-shot path. No REPL server in this
process.
*/
import lib.lib
import lib.net
import lib.json_rpc
import lib.event_loop
import lib.inotify
import lib.process
import lib.file
import lib.env
import lib.stat
import lib.time
import lib.unix_fds
import structures.string
import structures.json
import tools.wexec
import lib.str
import lib.dir
import compiler.module_graph


const int wbd_protocol = 4


/* ---- small helpers ---- */

void wbd_err(char* text):
	write(2, text, strlen(text))


void wbd_err2(char* a, char* b):
	wbd_err(a)
	wbd_err(b)
	wbd_err(c"\n")


void wbd_out(char* text):
	write(1, text, strlen(text))


char* wbd_arg(int argv, int i):
	char** slot = cast(char**, argv + i * __word_size__)
	return *slot


# "./x/./y" style prefixes are stripped so closure entries and event
# paths compare as the plain repo-relative spelling bin/wv2 deps prints.
char* wbd_strip_dot(char* path):
	while ((path[0] == '.') && (path[1] == '/')): path = path + 2
	return path


char* wbd_join(char* dir, char* name):
	if (dir[0] == 0): return strclone(name)
	string_builder* s = string_new()
	string_append(s, dir)
	string_append_char(s, '/')
	string_append(s, name)
	char* joined = s.data
	free(s)
	return joined


char* wbd_cwd():
	char* buf = cast(char*, malloc(4096))
	int n = getcwd(buf, 4096)
	if (n < 0): buf[0] = 0
	return buf


int wbd_is_arch_word(char* word):
	if (strcmp(word, c"x64") == 0): return 1
	if (strcmp(word, c"arm64") == 0): return 1
	if (strcmp(word, c"arm64_android") == 0): return 1
	if (strcmp(word, c"arm64_darwin") == 0): return 1
	if (strcmp(word, c"win64") == 0): return 1
	if (strcmp(word, c"wasm") == 0): return 1
	return 0


# sub = 0: no subcommand word (bin/wexec takes its arguments directly).
char** wbd_argv_from(char* tool, char* sub, list[char*] args):
	int first = 2
	if (sub == 0): first = 1
	char** argv = strv_new(args.length + first)
	strv_set(argv, 0, tool)
	if (sub != 0): strv_set(argv, 1, sub)
	int i = 0
	while (i < args.length):
		strv_set(argv, i + first, args[i])
		i = i + 1
	return argv


/* ---- daemon state ---- */

struct wbd_entry:
	char* key
	char* stdout_text
	char* stderr_text
	int status
	list[char*] closure
	char* sub                # the request, to re-run it after an edit
	list[char*] args
	int node                 # its answer node in wbd_graph
	int used_ms              # last stored or served
	int dropped              # being invalidated (wbd_invalidate_paths)


char* wbd_socket_path
char* wbd_root
char* wbd_self_name          # basename of our binary when it lives in bin/, else 0
int wbd_inotify_fd
map[int, char*] wbd_watch_dirs
int wbd_watch_count
int wbd_rewatch_pending
list[wbd_entry*] wbd_cache
int wbd_hits
int wbd_misses
int wbd_invalidations
int wbd_requests
int wbd_started_ms
int wbd_stale
event_loop* wbd_loop
jsonrpc_server* wbd_server
int wbd_prewarm_enabled
char* wbd_prewarm_manifest   # 0 = bin/wtest's default manifest
process* wbd_prewarm_proc
int wbd_prewarm_timer        # pending debounce timer id, 0 = none
int wbd_prewarm_poll_timer
int wbd_prewarm_runs
int wbd_idle_timeout_ms       # 0 = serve until stopped
int wbd_last_activity_ms
int wbd_listen_fd
int wbd_stopping              # listener closed; exit once no build is in flight
int wbd_defhash_rehashes      # save-time defhash runs queued
int wbd_defhash_served        # index records handed to bin/wtest


/* ---- build RPC state ---- */

# One accepted client. Descriptors that arrived with its bytes
# (SCM_RIGHTS) collect in fds until a build request takes them.
struct wbd_conn:
	int fd
	frame_reader* reader
	list[int] fds
	int open
	int watching
	int building
	void* watch              # the wbd_watch this client subscribed with, else 0


struct wbd_build:
	wbd_conn* conn
	json_value* id
	int pid
	int report_fd
	string_builder* report
	int fork_seq


list[wbd_conn*] wbd_conns
int wbd_builds_active
int wbd_builds_done
int wbd_hashes_merged


/* ---- watch state (the "watch mode" section further down) ---- */

const int wbd_watch_targets = 0     # watch TARGET...
const int wbd_watch_changed = 1     # watch --changed
const int wbd_watch_check = 2       # watch --check FILE...


# One FILE of a 'watch --check'.
struct wbd_watch_file:
	char* path
	map[char*, int] closure  # the files its last complete check read
	int loose                # closure unknown (the check failed): any source save re-checks
	int dirty


# One subscribed client. A watch is never freed, only detached (conn 0):
# a handful exist over a daemon's life, and the timer, report and event
# paths can then hold the pointer across a drain that ends it.
struct wbd_watch:
	wbd_conn* conn           # 0 once the watch has ended
	int mode
	list[char*] args         # targets: bin/wexec's arguments; changed: its flags; check: bin/wv2 check's
	char** envp
	int mask
	int debounce_ms
	char* manifest_path      # the '-f' manifest, else 0
	int no_cache
	map[char*, int] inputs   # targets: the files the last run's cache keys read
	int planned              # ... once a run has reported them
	int loose                # ... and they are not the whole story: every save outside bin/ runs
	list[wbd_watch_file*] files
	list[char*] saved        # paths saved since the last run started
	map[char*, int] saved_set
	int dirty_run            # a save reached the closure: run
	int dirty_probe          # a save that may have changed the closure: ask a probe
	map[char*, char*] keys   # ... and each target's key, for a probe to compare
	int timer                # the debounce timer, 0 = none
	int burst                # saves are pending since burst_ms
	int burst_ms
	int pid                  # the run or probe child, 0 = none
	int probing
	int report_fd
	string_builder* report
	int fork_seq
	int started_ms
	int runs


list[wbd_watch*] wbd_watches
int wbd_watch_runs
int wbd_watch_probes
int wbd_idle_timer            # the --idle-timeout-ms interval, 0 while a watch pauses it

# Invalidation sequence numbers: every inotify event that drops warm
# build state bumps wbd_seq, so a build child's report (computed after
# its fork) can tell which of its answers were overtaken by an edit.
int wbd_seq
int wbd_clear_seq                  # last event that dropped every hash
int wbd_manifest_seq               # last event that dropped the manifest
map[char*, int] wbd_touched        # path -> seq of its last event (while builds run)
list[char*] wbd_touched_dirs       # directories whose whole subtree was dropped (while builds run)
list[int] wbd_touched_dir_seqs     # ... and the seq of each drop
map[char*, char*] wbd_hash_sig     # path -> stat signature its warm hash was taken under
char* wbd_manifest_stderr          # what generating the warm manifest printed


int wbd_watch_mask():
	return IN_MODIFY | IN_CLOSE_WRITE | IN_MOVED_FROM() | IN_MOVED_TO() | IN_CREATE | IN_DELETE | IN_DELETE_SELF() | IN_MOVE_SELF


# Adds a watch for rel ("" = the root) and, recursively, every
# non-dot subdirectory under it.
void wbd_watch_tree(char* rel):
	char* path = rel
	if (rel[0] == 0): path = c"."
	int wd = inotify_add_watch(wbd_inotify_fd, path, wbd_watch_mask() | IN_ONLYDIR)
	if (wd < 0): return
	if ((wd in wbd_watch_dirs) == 0): wbd_watch_count = wbd_watch_count + 1
	wbd_watch_dirs[wd] = strclone(rel)
	list[dir_entry*] entries = dir_read(path)
	if (entries == 0): return
	for dir_entry* e in entries:
		if ((e.kind == DIR_KIND_DIR) && (e.name[0] != '.')):
			char* child = wbd_join(rel, e.name)
			wbd_watch_tree(child)
			free(child)
	dir_entries_free(entries)


void wbd_on_inotify(int fd, int revents, void* ctx);
void wbd_begin_stop();
void wbd_watch_end_idle();


/* ---- warm build state (see the header comment's "build:" notes) ---- */

# A statx-based identity of a file's current content: size, inode,
# mtime and ctime (seconds and nanoseconds), or "-" when it is missing.
char* wbd_file_sig(char* path):
	char* buf = cast(char*, malloc(FILE_STATX_BUF_SIZE))
	int err = statx(path, 0, FILE_STATX_BASIC_STATS, buf)
	if (err != 0):
		free(buf)
		return strclone(c"-")
	string_builder* s = string_new()
	string_append_int(s, load_word(buf + FILE_STATX_SIZE_OFFSET))
	string_append_char(s, ':')
	string_append_int(s, load_word(buf + FILE_STATX_INO_OFFSET))
	string_append_char(s, ':')
	string_append_int(s, load_word(buf + FILE_STATX_MTIME_OFFSET))
	string_append_char(s, '.')
	string_append_int(s, load_int32(buf + FILE_STATX_MTIME_OFFSET + 8))
	string_append_char(s, ':')
	string_append_int(s, load_word(buf + FILE_STATX_CTIME_OFFSET))
	string_append_char(s, '.')
	string_append_int(s, load_int32(buf + FILE_STATX_CTIME_OFFSET + 8))
	free(buf)
	char* sig = s.data
	free(s)
	return sig


# Only plain repo-relative paths inside the watched tree are kept warm:
# nothing absolute, nothing reaching out with '..', nothing under an
# unwatched dot directory, and one spelling per file ('./x' is not).
int wbd_hash_path_ok(char* path):
	if ((path[0] == 0) || (path[0] == '/') || (path[0] == '.')): return 0
	if (contains(path, c"..") || contains(path, c"/.") || contains(path, c"//")): return 0
	return 1


void wbd_hashes_clear():
	wbd_seq = wbd_seq + 1
	wbd_clear_seq = wbd_seq
	deps_file_hashes = new map[char*, char*]
	wbd_hash_sig = new map[char*, char*]


void wbd_hash_forget(char* path):
	wbd_seq = wbd_seq + 1
	deps_file_hashes.remove(path)
	wbd_hash_sig.remove(path)
	if (wbd_builds_active > 0): wbd_touched[strclone(path)] = wbd_seq


# A directory appeared, vanished or moved: every warm hash under it goes.
void wbd_hashes_forget_under(char* dir):
	wbd_seq = wbd_seq + 1
	char* prefix = strjoin(dir, c"/")
	if (dir[0] == 0): prefix = strclone(c"")
	list[char*] paths = deps_file_hashes.keys()
	for char* path in paths:
		if (starts_with(path, prefix)):
			deps_file_hashes.remove(path)
			wbd_hash_sig.remove(path)
	if (wbd_builds_active > 0):
		wbd_touched_dirs.push(prefix)
		wbd_touched_dir_seqs.push(wbd_seq)
	else: free(prefix)


# Did an event since seq drop path (itself, or a directory above it)?
int wbd_touched_since(char* path, int seq):
	if (wbd_touched.get(path, 0) > seq): return 1
	int i = 0
	while (i < wbd_touched_dirs.length):
		if ((wbd_touched_dir_seqs[i] > seq) && starts_with(path, wbd_touched_dirs[i])): return 1
		i = i + 1
	return 0


void wbd_manifest_drop():
	wbd_seq = wbd_seq + 1
	wbd_manifest_seq = wbd_seq
	if (wexec_warm_manifest != 0):
		json_free(wexec_warm_manifest)
		wexec_warm_manifest = 0


# Before a build forks: re-stat every warm hash and drop the ones whose
# file changed without an inotify event reaching us.
void wbd_hashes_revalidate():
	list[char*] paths = deps_file_hashes.keys()
	for char* path in paths:
		char* sig = wbd_file_sig(path)
		char* known = wbd_hash_sig.get(path, 0)
		if ((known == 0) || (strcmp(known, sig) != 0)):
			deps_file_hashes.remove(path)
			wbd_hash_sig.remove(path)
		free(sig)


# Throws every watch away and walks the tree again: the recovery for a
# moved directory (its old watch descriptors would keep reporting the
# old path) and for an inotify queue overflow.
void wbd_rewatch():
	if (wbd_inotify_fd >= 0):
		event_loop_remove_fd(wbd_loop, wbd_inotify_fd)
		close(wbd_inotify_fd)
	wbd_inotify_fd = inotify_init_nonblocking()
	wbd_watch_dirs = new map[int, char*]
	wbd_watch_count = 0
	wbd_rewatch_pending = 0
	if (wbd_inotify_fd < 0): return
	wbd_watch_tree(c"")
	event_loop_add_fd(wbd_loop, wbd_inotify_fd, poll_in, wbd_on_inotify, 0)


/* ---- the memo's module graph (see the header comment) ---- */

# Node IDs index wbd_graph.modules. A file node (wbd_file_ids) stays until
# the whole memo is dropped; an answer node (a memo entry, or a re-check
# in flight) is forgotten and its ID reused when the answer goes.
module_dependency_graph* wbd_graph
map[char*, int] wbd_file_ids
list[wbd_entry*] wbd_node_entry     # answer node -> memo entry, else 0
list[void*] wbd_node_refresh        # answer node -> wbd_refresh in flight, else 0
list[int] wbd_free_nodes
int wbd_memo_seq                    # bumped by every event that can change an answer
int wbd_clears                      # whole-memo drops that dropped something
char* wbd_last_clear                # what caused the latest of them (static text)


void wbd_graph_reset():
	if (wbd_graph != 0): module_dependencies_free(wbd_graph)
	wbd_graph = module_graph_new()
	wbd_file_ids = new map[char*, int]
	wbd_node_entry = new list[wbd_entry*]
	wbd_node_refresh = new list[void*]
	wbd_free_nodes = new list[int]


int wbd_node_append(char* path):
	int id = module_graph_add_module(wbd_graph, path)
	wbd_node_entry.push(0)
	wbd_node_refresh.push(0)
	return id


int wbd_file_node(char* path):
	if (path in wbd_file_ids): return wbd_file_ids[path]
	int id = wbd_node_append(path)
	wbd_file_ids[strclone(path)] = id
	return id


# A new answer node depending on every file of closure.
int wbd_answer_node(list[char*] closure):
	int node = -1
	if (wbd_free_nodes.length > 0): node = wbd_free_nodes.pop()
	else: node = wbd_node_append(c"")
	for char* p in closure: module_dependency_add(wbd_graph, node, wbd_file_node(p), module_dependency_import)
	return node


void wbd_answer_node_release(int node):
	if (node < 0): return
	module_dependencies_forget(wbd_graph, node)
	wbd_node_entry[node] = 0
	wbd_node_refresh[node] = 0
	wbd_free_nodes.push(node)


# The answer nodes an edit to paths reaches: their transitive users in
# the graph. Paths no memoized answer read reach nothing.
list[int] wbd_affected_nodes(list[char*] paths):
	list[int] changed = new list[int]
	for char* p in paths:
		if (p in wbd_file_ids): changed.push(wbd_file_ids[p])
	list[int] marked = new list[int]
	if (changed.length > 0):
		marked.free()
		marked = module_dependencies_invalidate(wbd_graph, changed)
	changed.free()
	return marked


void wbd_entry_free(wbd_entry* e):
	wbd_answer_node_release(e.node)
	free(e.key)
	free(e.stdout_text)
	free(e.stderr_text)
	for char* p in e.closure: free(p)
	e.closure.free()
	free(e.sub)
	for char* a in e.args: free(a)
	e.args.free()
	free(cast(char*, e))


void wbd_refresh_queue_entry(wbd_entry* e);
void wbd_refresh_mark_stale(void* refresh);
void wbd_refresh_drop_all();


# Drops the whole memo; why names the event in 'status' (last_clear).
void wbd_clear_all(char* why):
	wbd_memo_seq = wbd_memo_seq + 1
	if (wbd_cache.length > 0):
		wbd_invalidations = wbd_invalidations + wbd_cache.length
		wbd_clears = wbd_clears + 1
		wbd_last_clear = why
	for wbd_entry* e in wbd_cache: wbd_entry_free(e)
	wbd_cache = new list[wbd_entry*]
	wbd_refresh_drop_all()
	wbd_graph_reset()


# Drops every memoized answer that read one of paths (queueing each for a
# background re-check) and marks a re-check in flight that read one stale.
void wbd_invalidate_paths(list[char*] paths):
	wbd_memo_seq = wbd_memo_seq + 1
	list[int] marked = wbd_affected_nodes(paths)
	if (marked.length == 0):
		marked.free()
		return
	list[wbd_entry*] dropped = new list[wbd_entry*]
	for int id in marked:
		wbd_entry* hit = wbd_node_entry[id]
		if (hit != 0):
			hit.dropped = 1
			dropped.push(hit)
		if (wbd_node_refresh[id] != 0): wbd_refresh_mark_stale(wbd_node_refresh[id])
	marked.free()
	if (dropped.length > 0):
		list[wbd_entry*] kept = new list[wbd_entry*]
		for wbd_entry* e in wbd_cache:
			if (e.dropped == 0): kept.push(e)
		for wbd_entry* gone in dropped:
			wbd_invalidations = wbd_invalidations + 1
			wbd_refresh_queue_entry(gone)
			wbd_entry_free(gone)
		wbd_cache = kept
	dropped.free()


# A directory appeared, vanished or moved: the answers that read a path
# under it, or under its bin/ twin (the compiler's fallback search root,
# which a path appearing under dir would now shadow).
void wbd_invalidate_under(char* dir):
	if (dir[0] == 0):
		wbd_clear_all(c"checkout root moved")
		return
	char* prefix = strjoin(dir, c"/")
	char* shadow = strjoin(c"bin/", prefix)
	list[char*] paths = new list[char*]
	for char* path, int id in wbd_file_ids:
		if (starts_with(path, prefix) || starts_with(path, shadow)): paths.push(path)
	wbd_invalidate_paths(paths)
	paths.free()
	free(prefix)
	free(shadow)


wbd_entry* wbd_lookup(char* key):
	for wbd_entry* e in wbd_cache:
		if (strcmp(e.key, key) == 0):
			return e
	return 0


/* ---- test_changed prewarm (bin/wtest cache -f <manifest>) ---- */

int wbd_prewarm_running():
	if (wbd_prewarm_proc == 0): return 0
	int status = process_try_wait(wbd_prewarm_proc)
	if (status == process_status_running): return 1
	process_free(wbd_prewarm_proc)
	wbd_prewarm_proc = 0
	wbd_prewarm_runs = wbd_prewarm_runs + 1
	return 0


void wbd_prewarm_wait():
	if (wbd_prewarm_proc == 0): return
	process_wait(wbd_prewarm_proc)
	process_free(wbd_prewarm_proc)
	wbd_prewarm_proc = 0
	wbd_prewarm_runs = wbd_prewarm_runs + 1


void wbd_prewarm_poll(int id, void* ctx):
	wbd_prewarm_poll_timer = 0
	if (wbd_prewarm_running()):
		wbd_prewarm_poll_timer = event_loop_add_timer(wbd_loop, 250, wbd_prewarm_poll, 0)


void wbd_prewarm_fire(int id, void* ctx):
	wbd_prewarm_timer = 0
	if (wbd_prewarm_running()):
		# One writer of bin/.wtest_deps_cache at a time: try again once
		# the current pass is done.
		wbd_prewarm_timer = event_loop_add_timer(wbd_loop, 500, wbd_prewarm_fire, 0)
		return
	char** argv = strv_new(4)
	strv_set(argv, 0, c"bin/wtest")
	strv_set(argv, 1, c"cache")
	if (wbd_prewarm_manifest != 0):
		strv_set(argv, 2, c"-f")
		strv_set(argv, 3, wbd_prewarm_manifest)
	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_null
	opts.stdout_mode = process_null
	opts.stderr_mode = process_null
	wbd_prewarm_proc = process_spawn(c"bin/wtest", argv, opts)
	free(cast(char*, opts))
	free(cast(char*, argv))
	if ((wbd_prewarm_proc != 0) && (wbd_prewarm_poll_timer == 0)):
		wbd_prewarm_poll_timer = event_loop_add_timer(wbd_loop, 250, wbd_prewarm_poll, 0)


# Debounced: an editor save is often several events, a branch switch
# hundreds; one prewarm runs after the burst settles.
void wbd_prewarm_schedule(int delay_ms):
	if (wbd_prewarm_enabled == 0): return
	if (wbd_prewarm_timer != 0): event_loop_cancel_timer(wbd_loop, wbd_prewarm_timer)
	wbd_prewarm_timer = event_loop_add_timer(wbd_loop, delay_ms, wbd_prewarm_fire, 0)


char* wbd_prewarm_state():
	if (wbd_prewarm_enabled == 0): return c"disabled"
	if (wbd_prewarm_running()): return c"running"
	if (wbd_prewarm_timer != 0): return c"pending"
	return c"idle"


/* ---- inotify event handling ---- */

int wbd_in_bin(char* dir):
	if (strcmp(dir, c"bin") == 0): return 1
	return starts_with(dir, c"bin/")


void wbd_defhash_rehash(char* path);
void wbd_watch_note_file(char* path, char* name, int mask, int bin);
void wbd_watch_note_dir(char* dir, int bin);
void wbd_watch_note_all();
void wbd_watch_note_compiler();


void wbd_handle_event(inotify_event* ev):
	if (ev.mask & IN_Q_OVERFLOW):
		wbd_rewatch_pending = 1
		wbd_clear_all(c"inotify queue overflow")
		wbd_hashes_clear()
		wbd_manifest_drop()
		wbd_prewarm_schedule(1500)
		wbd_watch_note_all()
		return
	char* dir = wbd_watch_dirs.get(ev.wd, 0)
	if (dir == 0): return
	if (ev.name_length == 0):
		# The watched directory itself went away or moved.
		if (ev.mask & (IN_DELETE_SELF() | IN_MOVE_SELF)):
			if (ev.mask & IN_MOVE_SELF): wbd_rewatch_pending = 1
			wbd_invalidate_under(dir)
			wbd_hashes_forget_under(dir)
			if (wbd_in_bin(dir) == 0): wbd_manifest_drop()
			wbd_watch_note_dir(dir, wbd_in_bin(dir))
		return
	int changing = IN_CREATE | IN_DELETE | IN_MOVED_FROM() | IN_MOVED_TO()
	if (ev.mask & IN_ISDIR):
		if (ev.name[0] == '.'): return
		char* sub = wbd_join(dir, ev.name)
		if (ev.mask & changing):
			# Any path under it may have appeared or vanished (a file
			# created in a new directory before its watch exists sends
			# no event of its own).
			wbd_hashes_forget_under(sub)
			if (wbd_in_bin(dir) == 0): wbd_manifest_drop()
			wbd_invalidate_under(sub)
			# docs/diagnostics/ appearing or vanishing changes every
			# record's "explain" field (see below).
			if ((strcmp(sub, c"docs") == 0) || (strcmp(sub, c"docs/diagnostics") == 0)): wbd_clear_all(c"diagnostic explanations changed")
			wbd_watch_note_dir(sub, wbd_in_bin(dir))
		if (ev.mask & IN_CREATE): wbd_watch_tree(sub)
		if (ev.mask & (IN_MOVED_FROM() | IN_MOVED_TO())): wbd_rewatch_pending = 1
		free(sub)
		if ((ev.mask & changing) && (wbd_in_bin(dir) == 0)): wbd_prewarm_schedule(1500)
		return
	int bin = wbd_in_bin(dir)
	char* event_path = wbd_join(dir, ev.name)
	wbd_hash_forget(event_path)
	wbd_watch_note_file(event_path, ev.name, ev.mask, bin)
	free(event_path)
	if (bin == 0): wbd_manifest_drop()
	if (ends_with(ev.name, c".w")):
		list[char*] paths = new list[char*]
		paths.push(wbd_join(dir, ev.name))
		# A module appearing at P (created, or renamed over -- how many
		# editors save) can only redirect an import that resolved past a
		# missing P to the compiler's fallback search root, bin/P: every
		# cached closure resolved each import at its first candidate,
		# the working directory (an import found anywhere else prints an
		# absolute path, and such closures are never cached).
		if (ev.mask & (IN_CREATE | IN_MOVED_TO())): paths.push(strjoin(c"bin/", paths[0]))
		wbd_invalidate_paths(paths)
		# A finished save outside bin/ refreshes the defhash index.
		if ((bin == 0) && (ev.mask & (IN_CLOSE_WRITE | IN_MOVED_TO()))): wbd_defhash_rehash(paths[0])
		for char* p in paths: free(p)
		paths.free()
		# Sources under bin/ are scratch files of tests and tools,
		# never manifest roots worth re-warming bin/wtest for.
		if (bin == 0): wbd_prewarm_schedule(1500)
		return
	if (bin):
		if (strcmp(dir, c"bin") == 0):
			if ((strcmp(ev.name, c"wv2") == 0) || (strcmp(ev.name, c"wtest") == 0)):
				wbd_clear_all(c"bin/wv2 or bin/wtest replaced")
				wbd_prewarm_schedule(1500)
				wbd_watch_note_compiler()
			if (wbd_self_name != 0):
				if (strcmp(ev.name, wbd_self_name) == 0):
					if (ev.mask & (IN_MOVED_TO() | IN_CREATE | IN_CLOSE_WRITE)): wbd_stale = 1
			# The build RPC runs the executor compiled into this binary;
			# a rebuilt bin/wexec means the one-shot command it stands in
			# for may have moved on.
			if (strcmp(ev.name, c"wexec") == 0):
				if (ev.mask & (IN_MOVED_TO() | IN_CREATE | IN_CLOSE_WRITE)): wbd_stale = 1
		return
	# C-import headers are the compiler's only non-.w source inputs.
	if (ends_with(ev.name, c".h") || ends_with(ev.name, c".c")): wbd_clear_all(c"C header or source changed")
	# The "explain" field of a check --json record depends on which
	# explanations exist (compiler/explain.w).
	if (strcmp(dir, c"docs/diagnostics") == 0): wbd_clear_all(c"diagnostic explanation changed")
	if (strcmp(ev.name, c"build.base.json") == 0): wbd_prewarm_schedule(1500)


# Reads and applies every queued event without blocking. Called from
# the loop when the fd is readable AND at the top of every request, so
# an edit that finished before the request was sent is always seen
# before the answer is chosen.
void wbd_drain_events():
	if (wbd_inotify_fd < 0): return
	char* buf = cast(char*, malloc(INOTIFY_BUF_SIZE))
	inotify_event ev
	int n = read(wbd_inotify_fd, buf, INOTIFY_BUF_SIZE)
	while (n > 0):
		int off = 0
		while ((off >= 0) && (off < n)):
			off = inotify_event_parse(buf, n, off, &ev)
			if (off >= 0): wbd_handle_event(&ev)
		n = read(wbd_inotify_fd, buf, INOTIFY_BUF_SIZE)
	free(buf)
	if (wbd_rewatch_pending): wbd_rewatch()
	if (wbd_stale && (wbd_stopping == 0)):
		wbd_err(c"wbuildd: own binary (or bin/wexec) replaced; exiting once in-flight builds finish\n")
		wbd_begin_stop()


void wbd_on_inotify(int fd, int revents, void* ctx):
	wbd_drain_events()


/* ---- request handling ---- */

void wbd_touch():
	wbd_last_activity_ms = time_monotonic_ms()


# --idle-timeout-ms: a daemon nobody has asked anything for that long
# (and with no prewarm in flight) exits on its own -- the safety net a
# test uses so a failed run cannot leave a daemon behind.
void wbd_idle_check(int id, void* ctx):
	if (wbd_prewarm_running() || (wbd_builds_active > 0) || wbd_stopping): return
	# (A registered watch pauses this timer altogether: wbd_idle_pause.)
	if (time_monotonic_ms() - wbd_last_activity_ms > wbd_idle_timeout_ms):
		wbd_err(c"wbuildd: idle timeout; exiting\n")
		wbd_begin_stop()


json_value* wbd_error_result(char* message):
	json_value* result = json_object()
	json_object_set(result, c"error", json_string(message))
	return result


json_value* wbd_output_result(char* out, char* err, int status, int cached):
	json_value* result = json_object()
	json_object_set(result, c"stdout", json_string(out))
	json_object_set(result, c"stderr", json_string(err))
	json_object_set(result, c"status", json_int(status))
	json_object_set(result, c"cached", json_bool(cached))
	return result


# Validates the common request envelope and returns its argument list,
# or 0 with *why set.
list[char*] wbd_request_args(json_value* params, char** why):
	if ((params == 0) || (params.type != json_type_object())):
		*why = c"params must be an object"
		return 0
	json_value* protocol = json_object_get(params, c"protocol")
	if ((protocol == 0) || (protocol.type != json_type_int()) || (protocol.int_value != wbd_protocol)):
		*why = c"protocol mismatch"
		return 0
	json_value* cwd = json_object_get(params, c"cwd")
	if ((cwd == 0) || (cwd.type != json_type_string()) || (strcmp(cwd.string_value, wbd_root) != 0)):
		*why = c"client working directory differs from the daemon's root"
		return 0
	json_value* args = jfield_array(params, c"args")
	if (args == 0):
		*why = c"args must be an array"
		return 0
	list[char*] out = new list[char*]
	int i = 0
	while (i < json_array_length(args)):
		json_value* a = json_array_get(args, i)
		if (a.type != json_type_string()):
			*why = c"args must be strings"
			return 0
		out.push(a.string_value)
		i = i + 1
	return out


char* wbd_key(char* sub, list[char*] args):
	string_builder* s = string_new()
	string_append(s, sub)
	for char* a in args:
		string_append_char(s, 10)
		string_append(s, a)
	char* key = s.data
	free(s)
	return key


# Parses 'bin/wv2 deps' stdout into a normalized closure list, or 0
# when any entry could escape the watched tree: absolute, '..', or under
# a dot directory, which is never watched (no event would reach it).
list[char*] wbd_parse_closure(char* text):
	list[char*] closure = new list[char*]
	string_builder* line = string_new()
	int i = 0
	int ok = 1
	while (ok):
		int c = text[i]
		if ((c == 10) || (c == 0)):
			if (line.length > 0):
				char* p = wbd_strip_dot(line.data)
				if (wbd_hash_path_ok(p) == 0): ok = 0
				else: closure.push(strclone(p))
			string_clear(line)
			if (c == 0): break
		else: string_append_char(line, c)
		i = i + 1
	string_free(line)
	if ((ok == 0) || (closure.length == 0)): return 0
	return closure


list[char*] wbd_clone_list(list[char*] items):
	list[char*] copy = new list[char*]
	for char* p in items: copy.push(strclone(p))
	return copy


void wbd_free_list(list[char*] items):
	if (items == 0): return
	for char* p in items: free(p)
	items.free()


const int wbd_cache_limit = 256


# Bounded memo: past the limit the oldest answer goes (it is only
# recomputed if asked for again).
void wbd_evict_oldest():
	list[wbd_entry*] kept = new list[wbd_entry*]
	int i = 1
	while (i < wbd_cache.length):
		kept.push(wbd_cache[i])
		i = i + 1
	wbd_entry_free(wbd_cache[0])
	wbd_cache = kept


# Memoizes an answer; takes ownership of key and closure.
void wbd_store(char* key, char* sub, list[char*] args, process_result* result, list[char*] closure):
	if (wbd_cache.length >= wbd_cache_limit): wbd_evict_oldest()
	wbd_entry* e = new wbd_entry()
	e.key = key
	e.stdout_text = strclone(result.stdout_text)
	e.stderr_text = strclone(result.stderr_text)
	e.status = result.status
	e.closure = closure
	e.sub = strclone(sub)
	e.args = wbd_clone_list(args)
	e.node = wbd_answer_node(closure)
	e.used_ms = time_monotonic_ms()
	e.dropped = 0
	wbd_node_entry[e.node] = e
	wbd_cache.push(e)


process_result* wbd_run_tool(char* tool, char* sub, list[char*] args, char* stdin_text, int timeout_ms):
	char** argv = wbd_argv_from(tool, sub, args)
	process_result* result = process_run(tool, argv, 0, stdin_text, timeout_ms)
	free(cast(char*, argv))
	return result


int wbd_closure_has_path(list[char*] closure, char* path):
	for char* p in closure:
		if (strcmp(p, path) == 0): return 1
	return 0


# The memo key of the 'bin/wv2 deps [arch] <root>' query whose closure
# pins a request's answer, with that query's own arguments in
# *deps_args; or 0 when the request cannot be cached: several roots, a
# root outside the watched tree, or --import-root (which changes what
# the root's imports resolve to).
char* wbd_deps_key(list[char*] args, list[char*]* deps_args):
	char* arch = 0
	char* root = 0
	int roots = 0
	for char* a in args:
		if (deps_import_root_width(a) > 0): return 0
		if (wbd_is_arch_word(a)): arch = a
		else if ((a[0] != '-') && ends_with(a, c".w")):
			root = a
			roots = roots + 1
	if (roots != 1): return 0
	if ((root[0] == '/') || contains(root, c"..")): return 0
	list[char*] query = new list[char*]
	if (arch != 0): query.push(strclone(arch))
	query.push(strclone(root))
	*deps_args = query
	return wbd_key(c"deps", query)


# The closure a deps run printed (deps_args from wbd_deps_key), or 0
# when it failed or does not pin the root down: the root itself must be
# in its own closure, or a path spelling mismatch would make edits to it
# invisible.
list[char*] wbd_closure_from(process_result* result, list[char*] deps_args):
	if (result.status != 0): return 0
	list[char*] closure = wbd_parse_closure(result.stdout_text)
	if (closure == 0): return 0
	if (wbd_closure_has_path(closure, wbd_strip_dot(deps_args[deps_args.length - 1])) == 0):
		wbd_free_list(closure)
		return 0
	return closure


# Does closure read only files that before also read?
int wbd_closure_within(list[char*] closure, list[char*] before):
	for char* p in closure:
		if (wbd_closure_has_path(before, p) == 0): return 0
	return 1


/* ---- compiler runs (jobs) ---- */

# One 'bin/wv2 <sub> <args>' run whose stdout and stderr are drained
# either by the event loop (a background re-check: in_loop) or by
# wbd_jobs_drive (a request waiting on it). Same bytes as process_run.
struct wbd_job:
	process* proc
	process_capture* out
	process_capture* err
	int out_open
	int err_open
	int in_loop
	int done
	int status
	void* owner              # the wbd_refresh it belongs to, or 0


wbd_job* wbd_job_start(char* sub, list[char*] args):
	char** argv = wbd_argv_from(c"bin/wv2", sub, args)
	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_null
	opts.stdout_mode = process_pipe
	opts.stderr_mode = process_pipe
	process* p = process_spawn(c"bin/wv2", argv, opts)
	free(cast(char*, opts))
	free(cast(char*, argv))
	if (p == 0): return 0
	wbd_job* job = new wbd_job()
	job.proc = p
	job.out = new process_capture()
	job.err = new process_capture()
	process_capture_init(job.out)
	process_capture_init(job.err)
	job.out_open = 1
	job.err_open = 1
	job.in_loop = 0
	job.done = 0
	job.status = 0
	job.owner = 0
	return job


void wbd_job_unwatch(wbd_job* job):
	if (job.in_loop == 0): return
	if (job.out_open): event_loop_remove_fd(wbd_loop, job.proc.stdout_fd)
	if (job.err_open): event_loop_remove_fd(wbd_loop, job.proc.stderr_fd)
	job.in_loop = 0


# Reaps the job once both streams are at EOF.
void wbd_job_check_done(wbd_job* job):
	if (job.done || job.out_open || job.err_open): return
	job.status = process_wait(job.proc)
	job.done = 1


# Reads what fd has; EOF (or an error) closes that stream.
void wbd_job_read(wbd_job* job, int fd):
	process_capture* buffer = job.err
	if (fd == job.proc.stdout_fd): buffer = job.out
	int n = process_capture_read(buffer, fd)
	# EAGAIN (-11) / EINTR (-4): nothing after all.
	if ((n > 0) || (n == -11) || (n == -4)): return
	if (job.in_loop): event_loop_remove_fd(wbd_loop, fd)
	if (fd == job.proc.stdout_fd): job.out_open = 0
	else: job.err_open = 0
	wbd_job_check_done(job)


void wbd_job_kill(wbd_job* job):
	if ((job != 0) && (job.done == 0)): process_kill(job.proc, sigkill)


# The job's answer (its output moves into the result); frees the job.
process_result* wbd_job_take(wbd_job* job):
	process_result* result = new process_result()
	result.status = job.status
	result.stdout_length = job.out.length
	result.stdout_text = process_capture_take(job.out)
	result.stderr_length = job.err.length
	result.stderr_text = process_capture_take(job.err)
	process_free(job.proc)
	free(cast(char*, job.out))
	free(cast(char*, job.err))
	free(cast(char*, job))
	return result


# Runs the jobs (0 entries are skipped) to completion in this call, the
# way process_run drains one child. Past timeout_ms every unfinished job
# is killed and reports process_status_timeout.
void wbd_jobs_drive(list[wbd_job*] jobs, int timeout_ms):
	for wbd_job* j in jobs:
		if (j != 0): wbd_job_unwatch(j)
	char* fds = cast(char*, malloc(jobs.length * 2 * 8 + 8))
	list[wbd_job*] slot_jobs = new list[wbd_job*]
	list[int] slot_fds = new list[int]
	int deadline = time_monotonic_ms() + timeout_ms
	while (1):
		slot_jobs.clear()
		slot_fds.clear()
		for wbd_job* job in jobs:
			if (job == 0): continue
			if (job.out_open):
				slot_jobs.push(job)
				slot_fds.push(job.proc.stdout_fd)
			if (job.err_open):
				slot_jobs.push(job)
				slot_fds.push(job.proc.stderr_fd)
		if (slot_fds.length == 0): break
		for i in range(slot_fds.length): process_pollfd_set(fds, i, slot_fds[i], 1)
		int wait_ms = deadline - time_monotonic_ms()
		int ready = 0
		if (wait_ms > 0): ready = poll(cast(int*, fds), slot_fds.length, wait_ms)
		if (ready == -4): continue
		if (ready <= 0):
			for wbd_job* late in jobs:
				if ((late != 0) && (late.done == 0)):
					wbd_job_kill(late)
					late.out_open = 0
					late.err_open = 0
					wbd_job_check_done(late)
					late.status = process_status_timeout
			break
		for i in range(slot_fds.length):
			if (process_pollfd_revents(fds, i) != 0): wbd_job_read(slot_jobs[i], slot_fds[i])
	free(fds)
	slot_jobs.free()
	slot_fds.free()


# Kills a job, waits for it and throws its output away.
void wbd_job_discard(wbd_job* job):
	if (job == 0): return
	wbd_job_kill(job)
	list[wbd_job*] one = new list[wbd_job*]
	one.push(job)
	wbd_jobs_drive(one, 10000)
	one.free()
	process_result_free(wbd_job_take(job))


/* ---- background re-check of invalidated answers ---- */

const int wbd_refresh_limit = 8
const int wbd_refresh_delay_ms = 200
const int wbd_refresh_timeout_ms = 600000


# An answer an edit dropped, to compute again. While it runs, an answer
# node depending on what the dropped answer read stands in for it in
# wbd_graph, so an event touching any of those files marks it stale.
struct wbd_refresh:
	char* key
	char* sub
	list[char*] args
	list[char*] closure       # what the dropped answer read
	int used_ms
	int attempts
	int stale
	int node                  # the stand-in answer node while running, else -1
	int seq                   # wbd_memo_seq when it started
	char* deps_key            # its closure's deps query (set while running)
	list[char*] deps_args
	wbd_job* deps_job         # that query, run alongside when not memoized
	wbd_job* request_job
	int timer                 # its timeout


list[wbd_refresh*] wbd_refresh_queue
wbd_refresh* wbd_refresh_current
int wbd_refresh_timer
int wbd_refresh_enabled
int wbd_refreshed             # answers re-checked in the background and stored
int wbd_refresh_discarded     # re-checks an edit overtook, or that failed


void wbd_refresh_clear_run(wbd_refresh* r):
	if (r.deps_key != 0): free(r.deps_key)
	wbd_free_list(r.deps_args)
	r.deps_key = 0
	r.deps_args = 0
	r.deps_job = 0
	r.request_job = 0


void wbd_refresh_free(wbd_refresh* r):
	wbd_refresh_clear_run(r)
	free(r.key)
	free(r.sub)
	wbd_free_list(r.args)
	wbd_free_list(r.closure)
	free(cast(char*, r))


void wbd_refresh_fire(int id, void* ctx);


void wbd_refresh_schedule(int delay_ms):
	if (wbd_refresh_enabled == 0): return
	if (wbd_refresh_timer != 0): event_loop_cancel_timer(wbd_loop, wbd_refresh_timer)
	wbd_refresh_timer = event_loop_add_timer(wbd_loop, delay_ms, wbd_refresh_fire, 0)


# The index of a queued deps re-check that another queued request's
# re-check covers (it runs that deps query alongside and stores it), or
# -1. Such a deps entry costs nothing to drop.
int wbd_refresh_covered_index():
	int found = -1
	for i in range(wbd_refresh_queue.length):
		wbd_refresh* q = wbd_refresh_queue[i]
		if (strcmp(q.sub, c"deps") != 0): continue
		for wbd_refresh* other in wbd_refresh_queue:
			if (strcmp(other.sub, c"deps") == 0): continue
			list[char*] deps_args = 0
			char* deps_key = wbd_deps_key(other.args, &deps_args)
			if (deps_key != 0):
				if (strcmp(deps_key, q.key) == 0): found = i
				free(deps_key)
			wbd_free_list(deps_args)
			if (found >= 0): return found
	return found


void wbd_refresh_enqueue(wbd_refresh* r):
	for wbd_refresh* queued in wbd_refresh_queue:
		if (strcmp(queued.key, r.key) == 0):
			wbd_refresh_free(r)
			return
	wbd_refresh_queue.push(r)
	if (wbd_refresh_queue.length > wbd_refresh_limit):
		# Over the bound: a deps query another queued request's run brings
		# along goes first, else the least recently used answer is not
		# re-checked.
		int oldest = wbd_refresh_covered_index()
		if (oldest < 0):
			oldest = 0
			for i in range(wbd_refresh_queue.length):
				if (wbd_refresh_queue[i].used_ms < wbd_refresh_queue[oldest].used_ms): oldest = i
		wbd_refresh* dropped = wbd_refresh_queue[oldest]
		wbd_refresh_queue.remove(oldest)
		wbd_refresh_free(dropped)
	# Debounced: a save is often several events, a checkout hundreds.
	wbd_refresh_schedule(wbd_refresh_delay_ms)


void wbd_refresh_queue_entry(wbd_entry* e):
	if ((wbd_refresh_enabled == 0) || wbd_stopping): return
	if (wbd_refresh_current != 0):
		# Being re-computed already: the event that dropped e marked that
		# run stale too, and it queues itself again.
		if (strcmp(wbd_refresh_current.key, e.key) == 0): return
	wbd_refresh* r = new wbd_refresh()
	r.key = strclone(e.key)
	r.sub = strclone(e.sub)
	r.args = wbd_clone_list(e.args)
	r.closure = wbd_clone_list(e.closure)
	r.used_ms = e.used_ms
	r.attempts = 0
	r.stale = 0
	r.seq = 0
	r.timer = 0
	r.node = -1
	r.deps_key = 0
	r.deps_args = 0
	wbd_refresh_enqueue(r)


# Save-time defhash (issue #485): queues 'defhash <path>' for a file
# just saved, whether or not anyone asked for it before. It goes last
# (used_ms 0) and evicts nothing a request used; until it runs, the
# only file it is known to read is the one saved.
void wbd_defhash_rehash(char* path):
	if ((wbd_refresh_enabled == 0) || wbd_stopping): return
	if (wbd_hash_path_ok(path) == 0): return
	list[char*] args = new list[char*]
	args.push(strclone(path))
	char* key = wbd_key(c"defhash", args)
	int known = wbd_lookup(key) != 0
	if (wbd_refresh_current != 0):
		if (strcmp(wbd_refresh_current.key, key) == 0): known = 1
	if (known):
		free(key)
		wbd_free_list(args)
		return
	wbd_refresh* r = new wbd_refresh()
	r.key = key
	r.sub = strclone(c"defhash")
	r.args = args
	r.closure = wbd_clone_list(args)
	r.used_ms = 0
	r.attempts = 0
	r.stale = 0
	r.seq = 0
	r.timer = 0
	r.node = -1
	r.deps_key = 0
	r.deps_args = 0
	wbd_defhash_rehashes = wbd_defhash_rehashes + 1
	wbd_refresh_enqueue(r)


void wbd_refresh_mark_stale(void* refresh):
	wbd_refresh* r = cast(wbd_refresh*, refresh)
	r.stale = 1
	# Its answer is outdated already: stop computing it.
	wbd_job_kill(r.deps_job)
	wbd_job_kill(r.request_job)


void wbd_on_refresh_fd(int fd, int revents, void* ctx);
void wbd_refresh_timeout(int id, void* ctx);


void wbd_refresh_watch(wbd_refresh* r, wbd_job* job):
	if (job == 0): return
	job.owner = cast(void*, r)
	job.in_loop = 1
	event_loop_add_fd(wbd_loop, job.proc.stdout_fd, poll_in, wbd_on_refresh_fd, cast(void*, job))
	event_loop_add_fd(wbd_loop, job.proc.stderr_fd, poll_in, wbd_on_refresh_fd, cast(void*, job))


# Spawns r's compiler runs; 0 when there is nothing (left) to do.
int wbd_refresh_start(wbd_refresh* r):
	wbd_refresh_clear_run(r)
	if (wbd_lookup(r.key) != 0): return 0
	list[char*] deps_args = 0
	r.deps_key = wbd_deps_key(r.args, &deps_args)
	if (r.deps_key == 0): return 0
	r.deps_args = deps_args
	if ((strcmp(r.deps_key, r.key) != 0) && (wbd_lookup(r.deps_key) == 0)):
		r.deps_job = wbd_job_start(c"deps", r.deps_args)
		if (r.deps_job == 0): return 0
	r.request_job = wbd_job_start(r.sub, r.args)
	if (r.request_job == 0):
		wbd_job_discard(r.deps_job)
		r.deps_job = 0
		return 0
	r.stale = 0
	r.seq = wbd_memo_seq
	r.node = wbd_answer_node(r.closure)
	wbd_node_refresh[r.node] = cast(void*, r)
	wbd_refresh_watch(r, r.deps_job)
	wbd_refresh_watch(r, r.request_job)
	r.timer = event_loop_add_timer(wbd_loop, wbd_refresh_timeout_ms, wbd_refresh_timeout, cast(void*, r))
	wbd_refresh_current = r
	return 1


# The better of two queued re-checks: a request other than deps first
# (its run brings the deps answer along), then the most recently used.
int wbd_refresh_better(wbd_refresh* a, wbd_refresh* b):
	int a_deps = strcmp(a.sub, c"deps") == 0
	int b_deps = strcmp(b.sub, c"deps") == 0
	if (a_deps != b_deps): return b_deps
	return a.used_ms > b.used_ms


void wbd_refresh_next():
	while ((wbd_refresh_current == 0) && (wbd_refresh_queue.length > 0) && (wbd_stopping == 0)):
		int best = 0
		for i in range(wbd_refresh_queue.length):
			if (wbd_refresh_better(wbd_refresh_queue[i], wbd_refresh_queue[best])): best = i
		wbd_refresh* r = wbd_refresh_queue[best]
		wbd_refresh_queue.remove(best)
		if (wbd_refresh_start(r) == 0): wbd_refresh_free(r)


void wbd_refresh_fire(int id, void* ctx):
	wbd_refresh_timer = 0
	# An edit still queued in inotify would overtake the run it starts.
	wbd_drain_events()
	wbd_refresh_next()


# Both runs are done: keep the answer unless an edit overtook it.
void wbd_refresh_finish(wbd_refresh* r):
	if (r.timer != 0):
		event_loop_cancel_timer(wbd_loop, r.timer)
		r.timer = 0
	# Events that landed while it ran go first: one touching a file the
	# dropped answer read marks r stale through its stand-in node (and
	# one dropping the whole memo, through wbd_refresh_current).
	wbd_drain_events()
	wbd_refresh_current = 0
	process_result* request = wbd_job_take(r.request_job)
	process_result* deps = 0
	if (r.deps_job != 0): deps = wbd_job_take(r.deps_job)
	r.request_job = 0
	r.deps_job = 0
	wbd_answer_node_release(r.node)
	r.node = -1
	list[char*] closure = 0
	if ((r.stale == 0) && (request.status >= 0)):
		if (deps != 0): closure = wbd_closure_from(deps, r.deps_args)
		else if (strcmp(r.deps_key, r.key) == 0): closure = wbd_closure_from(request, r.deps_args)
		else:
			wbd_entry* known = wbd_lookup(r.deps_key)
			if (known != 0): closure = wbd_clone_list(known.closure)
	# A run that read a file the dropped answer did not (its imports
	# changed) has no stand-in edge to that file: trust it only when no
	# event at all came in while it ran.
	int overtaken = r.stale
	if ((closure != 0) && (wbd_memo_seq != r.seq) && (wbd_closure_within(closure, r.closure) == 0)):
		wbd_free_list(closure)
		closure = 0
		overtaken = 1
	if (closure != 0):
		if ((deps != 0) && (wbd_lookup(r.deps_key) == 0)):
			wbd_store(strclone(r.deps_key), c"deps", r.deps_args, deps, wbd_clone_list(closure))
		if (wbd_lookup(r.key) == 0): wbd_store(strclone(r.key), r.sub, r.args, request, closure)
		else: wbd_free_list(closure)
		wbd_refreshed = wbd_refreshed + 1
	else: wbd_refresh_discarded = wbd_refresh_discarded + 1
	int again = (closure == 0) && overtaken && (r.attempts < 3) && (wbd_stopping == 0) && (wbd_lookup(r.key) == 0)
	process_result_free(request)
	if (deps != 0): process_result_free(deps)
	if (again):
		r.attempts = r.attempts + 1
		wbd_refresh_clear_run(r)
		wbd_refresh_enqueue(r)
	else:
		wbd_refresh_free(r)
		if (wbd_refresh_queue.length > 0): wbd_refresh_schedule(0)


void wbd_on_refresh_fd(int fd, int revents, void* ctx):
	wbd_job* job = cast(wbd_job*, ctx)
	wbd_refresh* r = cast(wbd_refresh*, job.owner)
	wbd_job_read(job, fd)
	if (r != wbd_refresh_current): return
	if (r.request_job.done == 0): return
	if ((r.deps_job != 0) && (r.deps_job.done == 0)): return
	wbd_refresh_finish(r)


# A re-check that hangs is killed and not retried.
void wbd_refresh_timeout(int id, void* ctx):
	wbd_refresh* r = cast(wbd_refresh*, ctx)
	r.timer = 0
	r.attempts = 99
	wbd_refresh_mark_stale(cast(void*, r))


# A request whose answer, or whose closure's deps answer, is being
# re-checked right now waits for that run rather than start a second
# one; a queued re-check of it is simply left to the request.
void wbd_refresh_settle(char* key, char* deps_key):
	wbd_refresh* r = wbd_refresh_current
	if (r != 0):
		int shares = strcmp(r.key, key) == 0
		if (deps_key != 0):
			if (strcmp(r.key, deps_key) == 0): shares = 1
			if ((r.deps_job != 0) && (strcmp(r.deps_key, deps_key) == 0)): shares = 1
		if (shares):
			list[wbd_job*] jobs = new list[wbd_job*]
			jobs.push(r.request_job)
			jobs.push(r.deps_job)
			wbd_jobs_drive(jobs, wbd_refresh_timeout_ms)
			jobs.free()
			wbd_refresh_finish(r)
	int i = 0
	while (i < wbd_refresh_queue.length):
		wbd_refresh* queued = wbd_refresh_queue[i]
		if (strcmp(queued.key, key) == 0):
			wbd_refresh_queue.remove(i)
			wbd_refresh_free(queued)
		else: i = i + 1


# The whole memo is going: nothing queued is worth re-checking, and the
# run in flight is outdated (and loses its node with the graph).
void wbd_refresh_drop_all():
	for wbd_refresh* r in wbd_refresh_queue: wbd_refresh_free(r)
	wbd_refresh_queue = new list[wbd_refresh*]
	if (wbd_refresh_current != 0):
		wbd_refresh_current.attempts = 99
		wbd_refresh_mark_stale(cast(void*, wbd_refresh_current))
		wbd_refresh_current.node = -1


# Shutdown: nothing outlives the daemon.
void wbd_refresh_abort():
	wbd_refresh* r = wbd_refresh_current
	if (r == 0): return
	wbd_refresh_current = 0
	wbd_job_discard(r.deps_job)
	wbd_job_discard(r.request_job)
	r.deps_job = 0
	r.request_job = 0
	wbd_refresh_free(r)


char* wbd_refresh_state():
	if (wbd_refresh_enabled == 0): return c"disabled"
	if (wbd_refresh_current != 0): return c"running"
	if ((wbd_refresh_queue.length > 0) || (wbd_refresh_timer != 0)): return c"pending"
	return c"idle"


/* ---- queries ---- */

json_value* wbd_serve_miss(char* sub, list[char*] args, char* key, char* deps_key, list[char*] deps_args);


# The memoized answer of 'bin/wv2 <sub> <args...>' (a request's, or a
# 'watch --check' batch's): pending events must have been drained.
json_value* wbd_answer_wv2(char* sub, list[char*] args):
	for char* a in args:
		# Anything that writes files or runs programs is not a query.
		if (starts_with(a, c"-o") || starts_with(a, c"--ptx") || starts_with(a, c"--debug")):
			return wbd_error_result(c"unsupported flag for a daemon query")
	char* key = wbd_key(sub, args)
	list[char*] deps_args = 0
	char* deps_key = wbd_deps_key(args, &deps_args)
	wbd_refresh_settle(key, deps_key)
	json_value* answer = 0
	wbd_entry* hit = wbd_lookup(key)
	if (hit != 0):
		wbd_hits = wbd_hits + 1
		hit.used_ms = time_monotonic_ms()
		answer = wbd_output_result(hit.stdout_text, hit.stderr_text, hit.status, 1)
	else:
		wbd_misses = wbd_misses + 1
		answer = wbd_serve_miss(sub, args, key, deps_key, deps_args)
	free(key)
	if (deps_key != 0): free(deps_key)
	wbd_free_list(deps_args)
	return answer


# check / deps / symbols: memoized 'bin/wv2 <sub> <args...>'.
json_value* wbd_serve_wv2(char* sub, json_value* params):
	wbd_requests = wbd_requests + 1
	wbd_touch()
	wbd_drain_events()
	char* why = 0
	list[char*] args = wbd_request_args(params, &why)
	if (args == 0): return wbd_error_result(why)
	return wbd_answer_wv2(sub, args)


# Runs the request, and alongside it the deps query its closure needs
# when that is not memoized, then memoizes what it can.
json_value* wbd_serve_miss(char* sub, list[char*] args, char* key, char* deps_key, list[char*] deps_args):
	wbd_job* job = wbd_job_start(sub, args)
	if (job == 0): return wbd_error_result(c"could not run bin/wv2")
	wbd_job* deps_job = 0
	if ((deps_key != 0) && (strcmp(deps_key, key) != 0) && (wbd_lookup(deps_key) == 0)):
		deps_job = wbd_job_start(c"deps", deps_args)
	list[wbd_job*] jobs = new list[wbd_job*]
	jobs.push(job)
	jobs.push(deps_job)
	wbd_jobs_drive(jobs, 600000)
	jobs.free()
	process_result* result = wbd_job_take(job)
	process_result* deps = 0
	if (deps_job != 0): deps = wbd_job_take(deps_job)
	json_value* answer = 0
	if (result.status < 0): answer = wbd_error_result(c"bin/wv2 timed out or could not be waited for")
	else:
		if (deps_key != 0):
			list[char*] closure = 0
			if (strcmp(deps_key, key) == 0): closure = wbd_closure_from(result, deps_args)
			else if (deps != 0):
				closure = wbd_closure_from(deps, deps_args)
				if ((closure != 0) && (wbd_lookup(deps_key) == 0)):
					wbd_store(strclone(deps_key), c"deps", deps_args, deps, wbd_clone_list(closure))
			else:
				wbd_entry* known = wbd_lookup(deps_key)
				if (known != 0):
					known.used_ms = time_monotonic_ms()
					closure = wbd_clone_list(known.closure)
			if (closure != 0):
				if (wbd_lookup(key) == 0): wbd_store(strclone(key), sub, args, result, closure)
				else: wbd_free_list(closure)
		answer = wbd_output_result(result.stdout_text, result.stderr_text, result.status, 0)
	process_result_free(result)
	if (deps != 0): process_result_free(deps)
	return answer


json_value* wbd_handle_check(json_value* params, void* ctx):
	return wbd_serve_wv2(c"check", params)


json_value* wbd_handle_deps(json_value* params, void* ctx):
	return wbd_serve_wv2(c"deps", params)


json_value* wbd_handle_symbols(json_value* params, void* ctx):
	return wbd_serve_wv2(c"symbols", params)


json_value* wbd_handle_defhash(json_value* params, void* ctx):
	return wbd_serve_wv2(c"defhash", params)


# Writes the resident defhash index (header comment) for one
# test_changed request: a record per memoized 'defhash <path>' answer,
# with the digest of the path's content now. Every pending event was
# drained first, so each answer still matches that content. Returns the
# file's path, or 0 when it could not be written.
char* wbd_defhash_index_write():
	string_builder* out = string_new()
	int records = 0
	for wbd_entry* e in wbd_cache:
		if (e.dropped || (strcmp(e.sub, c"defhash") != 0) || (e.args.length != 1)): continue
		char* path = e.args[0]
		if (path[0] == '-'): continue
		char* digest = deps_file_digest(path, 1)
		if (digest == 0): continue
		json_value* rec = json_object()
		json_object_set(rec, c"path", json_string(path))
		json_object_set(rec, c"digest", json_string(digest))
		json_object_set(rec, c"status", json_int(e.status))
		json_object_set(rec, c"stdout", json_string(e.stdout_text))
		char* line = json_stringify(rec)
		string_append(out, line)
		string_append_char(out, 10)
		free(line)
		json_free(rec)
		free(digest)
		records = records + 1
	string_builder* name = string_new()
	string_append(name, c"bin/.wbuildd_defhash_index.")
	string_append_int(name, getpid())
	char* index_path = name.data
	free(name)
	int ok = file_write_text(index_path, out.data)
	string_free(out)
	if (ok == 0):
		free(index_path)
		return 0
	wbd_defhash_served = wbd_defhash_served + records
	return index_path


int wbd_defhash_indexed():
	int n = 0
	for wbd_entry* e in wbd_cache:
		if ((e.dropped == 0) && (strcmp(e.sub, c"defhash") == 0)): n = n + 1
	return n


json_value* wbd_handle_test_changed(json_value* params, void* ctx):
	wbd_requests = wbd_requests + 1
	wbd_touch()
	wbd_drain_events()
	char* why = 0
	list[char*] args = wbd_request_args(params, &why)
	if (args == 0): return wbd_error_result(why)
	int defhash = 0
	for char* a in args:
		if (strcmp(a, c"--run") == 0):
			return wbd_error_result(c"--run executes builds; not served by the read-only daemon")
		if (strcmp(a, c"--defhash-index") == 0): return wbd_error_result(c"--defhash-index is the daemon's own")
		if (strcmp(a, c"--defhash") == 0): defhash = 1
	char* stdin_text = 0
	json_value* input = json_object_get(params, c"stdin")
	if ((input != 0) && (input.type == json_type_string())): stdin_text = input.string_value
	wbd_prewarm_wait()
	wbd_misses = wbd_misses + 1
	char* index_path = 0
	if (defhash):
		# A save-time rehash in flight is about to land in the index.
		if (wbd_refresh_current != 0):
			if (strcmp(wbd_refresh_current.sub, c"defhash") == 0):
				char* running = strclone(wbd_refresh_current.key)
				wbd_refresh_settle(running, 0)
				free(running)
		index_path = wbd_defhash_index_write()
		if (index_path != 0):
			list[char*] with_index = wbd_clone_list(args)
			with_index.push(strclone(c"--defhash-index"))
			with_index.push(strclone(index_path))
			args = with_index
	process_result* result = wbd_run_tool(c"bin/wtest", c"changed", args, stdin_text, 0)
	if (index_path != 0):
		unlink(index_path)
		free(index_path)
		wbd_free_list(args)
	if (result == 0): return wbd_error_result(c"could not run bin/wtest")
	if (result.status < 0):
		process_result_free(result)
		return wbd_error_result(c"bin/wtest could not be waited for")
	json_value* answer = wbd_output_result(result.stdout_text, result.stderr_text, result.status, 0)
	process_result_free(result)
	return answer


json_value* wbd_handle_status(json_value* params, void* ctx):
	wbd_touch()
	wbd_drain_events()
	json_value* result = json_object()
	json_object_set(result, c"protocol", json_int(wbd_protocol))
	json_object_set(result, c"pid", json_int(getpid()))
	json_object_set(result, c"root", json_string(wbd_root))
	json_object_set(result, c"socket", json_string(wbd_socket_path))
	json_object_set(result, c"uptime_ms", json_int(time_monotonic_ms() - wbd_started_ms))
	json_object_set(result, c"cached_entries", json_int(wbd_cache.length))
	json_object_set(result, c"requests", json_int(wbd_requests))
	json_object_set(result, c"hits", json_int(wbd_hits))
	json_object_set(result, c"misses", json_int(wbd_misses))
	json_object_set(result, c"invalidations", json_int(wbd_invalidations))
	json_object_set(result, c"watched_dirs", json_int(wbd_watch_count))
	json_object_set(result, c"prewarm", json_string(wbd_prewarm_state()))
	json_object_set(result, c"prewarm_runs", json_int(wbd_prewarm_runs))
	json_object_set(result, c"builds", json_int(wbd_builds_done))
	json_object_set(result, c"builds_active", json_int(wbd_builds_active))
	json_object_set(result, c"warm_hashes", json_int(deps_file_hashes.length))
	json_object_set(result, c"hashes_merged", json_int(wbd_hashes_merged))
	json_object_set(result, c"warm_manifest", json_bool(wexec_warm_manifest != 0))
	json_object_set(result, c"graph_modules", json_int(wbd_graph.modules.length))
	json_object_set(result, c"memo_clears", json_int(wbd_clears))
	if (wbd_last_clear != 0): json_object_set(result, c"last_clear", json_string(wbd_last_clear))
	json_object_set(result, c"refresh", json_string(wbd_refresh_state()))
	json_object_set(result, c"refreshed", json_int(wbd_refreshed))
	json_object_set(result, c"refresh_discarded", json_int(wbd_refresh_discarded))
	json_object_set(result, c"defhash_indexed", json_int(wbd_defhash_indexed()))
	json_object_set(result, c"defhash_rehashes", json_int(wbd_defhash_rehashes))
	json_object_set(result, c"defhash_index_served", json_int(wbd_defhash_served))
	json_object_set(result, c"watches", json_int(wbd_watches.length))
	json_object_set(result, c"watch_runs", json_int(wbd_watch_runs))
	json_object_set(result, c"watch_probes", json_int(wbd_watch_probes))
	return result


# 'affected PATH...': the memoized requests an edit to those paths
# would drop, one per line ("<sub> <args>"), sorted; nothing is dropped.
json_value* wbd_handle_affected(json_value* params, void* ctx):
	wbd_touch()
	wbd_drain_events()
	char* why = 0
	list[char*] args = wbd_request_args(params, &why)
	if (args == 0): return wbd_error_result(why)
	list[char*] paths = new list[char*]
	for char* a in args: paths.push(wbd_strip_dot(a))
	list[int] marked = wbd_affected_nodes(paths)
	list[char*] lines = new list[char*]
	for int id in marked:
		wbd_entry* e = wbd_node_entry[id]
		if (e == 0): continue
		string_builder* line = string_new()
		string_append(line, e.sub)
		for char* a in e.args:
			string_append_char(line, ' ')
			string_append(line, a)
		# Insertion sort: a handful of lines, and a stable order to diff.
		int at = lines.length
		while ((at > 0) && (strcmp(lines[at - 1], line.data) > 0)): at = at - 1
		lines.insert(at, line.data)
		free(line)
	string_builder* out = string_new()
	for char* text in lines:
		string_append(out, text)
		string_append_char(out, 10)
	json_value* answer = wbd_output_result(out.data, c"", 0, 1)
	string_free(out)
	for char* text in lines: free(text)
	lines.free()
	marked.free()
	paths.free()
	return answer


json_value* wbd_handle_shutdown(json_value* params, void* ctx):
	wbd_begin_stop()
	return json_object()


# Stops listening right away (so 'stop' returns and a new daemon can
# bind the path), then exits once the builds in flight have answered.
void wbd_begin_stop():
	wbd_server.running = 0
	if (wbd_stopping == 0):
		wbd_stopping = 1
		if (wbd_listen_fd >= 0):
			event_loop_remove_fd(wbd_loop, wbd_listen_fd)
			close(wbd_listen_fd)
			wbd_listen_fd = -1
			unlink(wbd_socket_path)
	# A watch ends with the daemon (its client reconnects when the cause
	# is a replaced binary); one with a run in flight ends when that run
	# reports, like a build.
	wbd_watch_end_idle()
	if (wbd_builds_active == 0): event_loop_stop(wbd_loop)


/* ---- connections ---- */

void wbd_conn_close(wbd_conn* c):
	if (c.open == 0): return
	c.open = 0
	if (c.watching):
		event_loop_remove_fd(wbd_loop, c.fd)
		c.watching = 0
	frame_reader_free(c.reader)
	c.reader = 0
	close(c.fd)
	for int fd in c.fds: close(fd)
	c.fds = new list[int]
	list[wbd_conn*] kept = new list[wbd_conn*]
	for wbd_conn* other in wbd_conns:
		if (other != c): kept.push(other)
	wbd_conns = kept


# frame_reader_fill, but through recvmsg so descriptors a client sends
# along with its request (SCM_RIGHTS) are collected, not dropped.
int wbd_conn_fill(wbd_conn* c):
	frame_reader* r = c.reader
	if (r.offset > 0):
		int i = 0
		while (r.offset + i < r.length):
			r.buffer[i] = r.buffer[r.offset + i]
			i = i + 1
		r.length = r.length - r.offset
		r.offset = 0
	if (r.length == r.capacity):
		int new_capacity = r.capacity * 2
		r.buffer = realloc(r.buffer, r.capacity, new_capacity)
		r.capacity = new_capacity
	int* got = cast(int*, malloc(8 * __word_size__))
	int count = 0
	int n = unix_recv_fds(c.fd, r.buffer + r.length, r.capacity - r.length, got, 8, &count)
	for i in range(count): c.fds.push(got[i])
	free(cast(char*, got))
	if (n > 0): r.length = r.length + n
	return n


void wbd_start_build(wbd_conn* c, json_value* message);
void wbd_start_watch(wbd_conn* c, json_value* message);
void wbd_watch_hangup(wbd_conn* c);


# One framed message: 'build' is answered asynchronously (when its
# child exits); everything else goes through lib/json_rpc.w's dispatch.
void wbd_dispatch(wbd_conn* c, char* body):
	json_value* message = json_parse(body)
	if ((message != 0) && (message.type == json_type_object())):
		json_value* method = json_object_get(message, c"method")
		if ((method != 0) && (method.type == json_type_string()) && (strcmp(method.string_value, c"build") == 0) && json_object_has(message, c"id")):
			wbd_start_build(c, message)
			json_free(message)
			return
		char* name = jfield_string(message, c"method")
		if ((name != 0) && (strcmp(name, c"watch") == 0) && json_object_has(message, c"id")):
			wbd_start_watch(c, message)
			json_free(message)
			return
	if (message != 0): json_free(message)
	jsonrpc_handle_body(wbd_server, body, c.fd)


void wbd_on_conn_readable(int fd, int revents, void* ctx):
	wbd_conn* c = cast(wbd_conn*, ctx)
	int count = wbd_conn_fill(c)
	# EAGAIN (-11) / EINTR (-4): nothing to read after all.
	if ((count == -11) || (count == -4)): return
	int drained = 0
	while ((drained == 0) && c.open):
		int length = 0
		char* body = frame_take_buffered_message(c.reader, &length)
		if (body == 0): drained = 1
		else:
			wbd_dispatch(c, body)
			free(body)
	if (c.open && (c.reader.error || (count <= 0))):
		# A watch ends when its client goes away.
		if (c.watch != 0): wbd_watch_hangup(c)
		else if (c.building):
			# The client hung up (or broke framing) mid-build: stop
			# reading, keep the descriptor so the answer can still be
			# attempted, and let the build finish.
			if (c.watching):
				event_loop_remove_fd(wbd_loop, c.fd)
				c.watching = 0
		else: wbd_conn_close(c)
	if (wbd_server.running == 0): wbd_begin_stop()


# Accepted clients stay BLOCKING with a send timeout: lib/json_rpc.w's
# own listener makes them non-blocking, and a large answer (symbols of
# the whole compiler is megabytes) would then be cut short at the
# first EAGAIN inside write_all.
void wbd_on_listener(int fd, int revents, void* ctx):
	int client = socket_accept_connection(fd)
	if (client < 0): return
	socket_set_send_timeout(client, 30000)
	wbd_conn* c = new wbd_conn()
	c.fd = client
	c.reader = frame_reader_new(client)
	c.fds = new list[int]
	c.open = 1
	c.watching = 1
	c.building = 0
	c.watch = 0
	wbd_conns.push(c)
	event_loop_add_fd(wbd_loop, client, poll_in, wbd_on_conn_readable, cast(void*, c))


/* ---- build RPC ---- */

void wbd_set_cloexec(int fd):
	# F_SETFD (2), FD_CLOEXEC (1)
	sys_fcntl(fd, 2, 1)


void wbd_sigpipe_default():
	int* act = cast(int*, malloc(5 * __word_size__))
	act[0] = 0
	act[1] = 0
	act[2] = 0
	act[3] = 0
	act[4] = 0
	rt_sigaction(13, act, 0)
	free(act)


int wbd_umask(int mask):
	if (__word_size__ == 8): return syscall(95, mask, 0, 0)
	return syscall(60, mask, 0, 0)


char* wbd_read_fd_text(int fd):
	string_builder* s = string_new()
	char* buf = cast(char*, malloc(65536))
	int n = read(fd, buf, 65536)
	while (n > 0):
		string_append_bytes(s, buf, n)
		n = read(fd, buf, 65536)
	free(buf)
	char* text = s.data
	free(s)
	return text


int wbd_args_have(list[char*] args, char* flag):
	for char* a in args:
		if (strcmp(a, flag) == 0): return 1
	return 0


# Child side, before the executor runs: the default manifest. Warm, it
# is already parsed and only its generation's stderr is replayed.
# Cold, it is generated here with stderr captured, so the bytes can be
# replayed now and remembered; a failed generation is thrown away and
# left to wexec_load_manifest, which then fails exactly as one-shot.
# Returns the generated text when the daemon should keep it, else 0.
char* wbd_child_manifest(list[char*] args):
	if (wbd_args_have(args, c"-f")): return 0
	if (wexec_warm_manifest != 0):
		if (wbd_manifest_stderr != 0):
			write_all(2, wbd_manifest_stderr, strlen(wbd_manifest_stderr))
		return 0
	char* capture_path = strjoin(c"bin/.wbuildd.manifest_err.", itoa(getpid()))
	# O_RDWR | O_CREAT | O_TRUNC
	int capture = open(capture_path, 2 | 64 | 512, 384)
	unlink(capture_path)
	if (capture < 0): return 0
	# F_DUPFD (0): a spare copy of fd 2 to restore afterwards.
	int saved = sys_fcntl(2, 0, 10)
	dup2(capture, 2)
	int scan_tree = wexec_dirents_supported() || os_windows()
	char* text = manifest_source_text(0, scan_tree)
	dup2(saved, 2)
	close(saved)
	seek(capture, 0, 0)
	char* err_text = wbd_read_fd_text(capture)
	close(capture)
	if (text == 0): return 0
	json_value* parsed = json_parse(text)
	if (parsed == 0): return 0
	write_all(2, err_text, strlen(err_text))
	wexec_warm_manifest = parsed
	wexec_warm_manifest_label = manifest_source_label
	wbd_manifest_stderr = err_text
	return text


# What an executor child learned, for the daemon to keep: the content
# hashes it computed and, when it generated one, the default manifest.
json_value* wbd_child_report(char* manifest_text):
	json_value* report = json_object()
	json_value* hashes = json_object()
	if (deps_file_hashes != 0):
		for char* path, char* digest in deps_file_hashes:
			if (wbd_hash_path_ok(path)): json_object_set(hashes, path, json_string(digest))
	json_object_set(report, c"hashes", hashes)
	if (manifest_text != 0):
		json_object_set(report, c"manifest", json_string(manifest_text))
		json_object_set(report, c"manifest_label", json_string(wexec_warm_manifest_label))
		json_object_set(report, c"manifest_stderr", json_string(wbd_manifest_stderr))
	return report


void wbd_child_exit(json_value* report, int report_fd, int status):
	char* text = json_stringify(report)
	write_all(report_fd, text, strlen(text))
	close(report_fd)
	exit(status)


# The forked build child: becomes 'bin/wexec ARGS' in the client's
# stdio, environment and umask, runs the in-process executor, reports
# what it learned to the daemon, and exits with the executor's status.
void wbd_build_child(int* fds, list[char*] args, char** envp, int mask, int report_fd):
	wbd_sigpipe_default()
	dup2(fds[0], 0)
	dup2(fds[1], 1)
	dup2(fds[2], 2)
	# Nothing of the daemon's (listener, inotify, other clients' sockets
	# and build pipes) may leak into the build.
	for fd in range(3, 1024):
		if (fd != report_fd): close(fd)
	if (mask >= 0): wbd_umask(mask)
	environ_ptr = cast(int, envp)
	char* manifest_text = wbd_child_manifest(args)
	char** argv = wbd_argv_from(c"bin/wexec", 0, args)
	int status = wexec_main(args.length + 1, cast(int, argv))
	wbd_child_exit(wbd_child_report(manifest_text), report_fd, status)


void wbd_build_reply(wbd_conn* c, json_value* id, json_value* result):
	json_value* response = jsonrpc_response_result(id, result)
	jsonrpc_write_value(c.fd, response)
	json_free(response)


void wbd_build_refuse(wbd_conn* c, json_value* id, char* why):
	wbd_build_reply(c, json_clone(id), wbd_error_result(why))
	for int fd in c.fds: close(fd)
	c.fds = new list[int]


void wbd_on_build_report(int fd, int revents, void* ctx);


void wbd_start_build(wbd_conn* c, json_value* message):
	wbd_requests = wbd_requests + 1
	wbd_touch()
	wbd_drain_events()
	json_value* id = json_object_get(message, c"id")
	json_value* params = json_object_get(message, c"params")
	char* why = 0
	list[char*] args = wbd_request_args(params, &why)
	if (args == 0):
		wbd_build_refuse(c, id, why)
		return
	if (wbd_stopping):
		wbd_build_refuse(c, id, c"daemon is stopping")
		return
	if (c.building || (c.fds.length != 3)):
		wbd_build_refuse(c, id, c"a build needs the client's stdin, stdout and stderr descriptors")
		return
	json_value* env = jfield_array(params, c"env")
	if (env == 0):
		wbd_build_refuse(c, id, c"env must be an array")
		return
	char** envp = strv_new(json_array_length(env))
	int i = 0
	while (i < json_array_length(env)):
		json_value* entry = json_array_get(env, i)
		if (entry.type != json_type_string()):
			wbd_build_refuse(c, id, c"env entries must be strings")
			return
		strv_set(envp, i, entry.string_value)
		i = i + 1
	int mask = -1
	json_value* umask_value = json_object_get(params, c"umask")
	if ((umask_value != 0) && (umask_value.type == json_type_int())): mask = umask_value.int_value
	wbd_hashes_revalidate()
	int report_read = 0
	int report_write = 0
	if (process_make_pipe(&report_read, &report_write) != 0):
		wbd_build_refuse(c, id, c"cannot create the report pipe")
		return
	# The write end reaches the build child only: the programs its
	# steps exec must not hold it open past the child's exit.
	wbd_set_cloexec(report_read)
	wbd_set_cloexec(report_write)
	int* fds = cast(int*, malloc(3 * __word_size__))
	fds[0] = c.fds[0]
	fds[1] = c.fds[1]
	fds[2] = c.fds[2]
	wbd_seq = wbd_seq + 1
	int fork_seq = wbd_seq
	int pid = fork()
	if (pid == 0): wbd_build_child(fds, args, envp, mask, report_write)
	close(report_write)
	free(cast(char*, fds))
	for int passed in c.fds: close(passed)
	c.fds = new list[int]
	if (pid < 0):
		close(report_read)
		wbd_build_reply(c, json_clone(id), wbd_error_result(c"fork failed"))
		return
	c.building = 1
	wbd_builds_active = wbd_builds_active + 1
	wbd_build* b = new wbd_build()
	b.conn = c
	b.id = json_clone(id)
	b.pid = pid
	b.report_fd = report_read
	b.report = string_new()
	b.fork_seq = fork_seq
	event_loop_add_fd(wbd_loop, report_read, poll_in, wbd_on_build_report, cast(void*, b))
	# Tells the client the build is running (and which process to
	# forward its signals to): from here on it must never fall back to
	# the one-shot command, which would run the build a second time.
	json_value* started = json_object()
	json_object_set(started, c"pid", json_int(pid))
	# (jsonrpc_write_notification frees started.)
	jsonrpc_write_notification(c.fd, c"build_started", started)


# A JSON string's text; the parser leaves an empty string's data 0.
char* wbd_json_text(json_value* v):
	if (v.string_value == 0): return c""
	return v.string_value


# Keeps what the child learned, minus anything an inotify event
# overtook after the fork.
void wbd_merge_report(int fork_seq, json_value* report):
	if ((report == 0) || (report.type != json_type_object())): return
	json_value* hashes = json_object_get(report, c"hashes")
	if ((hashes != 0) && (hashes.type == json_type_object()) && (wbd_clear_seq <= fork_seq)):
		for char* path, json_value* digest in hashes.object_values:
			if ((digest.type != json_type_string()) || (wbd_hash_path_ok(path) == 0)): continue
			if (wbd_touched_since(path, fork_seq)): continue
			if (path in deps_file_hashes): continue
			deps_file_hashes[strclone(path)] = strclone(wbd_json_text(digest))
			wbd_hash_sig[strclone(path)] = wbd_file_sig(path)
			wbd_hashes_merged = wbd_hashes_merged + 1
	json_value* manifest = json_object_get(report, c"manifest")
	json_value* label = json_object_get(report, c"manifest_label")
	json_value* err = json_object_get(report, c"manifest_stderr")
	if ((manifest == 0) || (label == 0) || (err == 0)): return
	if ((manifest.type != json_type_string()) || (label.type != json_type_string()) || (err.type != json_type_string())):
		return
	if ((wbd_manifest_seq > fork_seq) || (wexec_warm_manifest != 0)): return
	json_value* parsed = json_parse(manifest.string_value)
	if (parsed == 0): return
	wexec_warm_manifest = parsed
	wexec_warm_manifest_label = strclone(wbd_json_text(label))
	wbd_manifest_stderr = strclone(wbd_json_text(err))


void wbd_on_build_report(int fd, int revents, void* ctx):
	wbd_build* b = cast(wbd_build*, ctx)
	char* buf = cast(char*, malloc(65536))
	int n = read(fd, buf, 65536)
	if (n > 0): string_append_bytes(b.report, buf, n)
	free(buf)
	if ((n > 0) || (n == -11) || (n == -4)): return
	# EOF: the child is exiting.
	event_loop_remove_fd(wbd_loop, fd)
	close(fd)
	int raw = 0
	wait4(b.pid, &raw, 0, 0)
	int status = process_decode_status(raw)
	# Events the build itself caused (its outputs) are applied first.
	wbd_drain_events()
	json_value* report = json_parse(b.report.data)
	wbd_merge_report(b.fork_seq, report)
	if (report != 0): json_free(report)
	string_free(b.report)
	wbd_builds_active = wbd_builds_active - 1
	wbd_builds_done = wbd_builds_done + 1
	if (wbd_builds_active == 0):
		wbd_touched = new map[char*, int]
		wbd_touched_dirs = new list[char*]
		wbd_touched_dir_seqs = new list[int]
	json_value* result = json_object()
	json_object_set(result, c"status", json_int(status))
	wbd_build_reply(b.conn, b.id, result)
	b.conn.building = 0
	wbd_conn_close(b.conn)
	wbd_touch()
	if (wbd_stopping): wbd_begin_stop()


/* ---- watch mode (docs/projects/wbuildd.md, "Watch mode") ----

A client's 'watch' request stays open: the daemon keeps a wbd_watch for
it and answers with notifications until the client goes away (or the
daemon stops). The loop lives here rather than in the client because
everything it needs is already resident: the inotify watches (so no
second watch set over the same tree), the event that drops a warm hash
or the warm manifest (so a run forks from exactly the state that event
left), and the build RPC's forked executor. The client only prints.

Three modes:

  targets  'watch TARGET...' runs 'bin/wexec ARGS' in the client's stdio
           (the build RPC's child), once at the start and again when a
           save concerns it. The child reports what its cache keys read
           (wexec_key_inputs) and the keys themselves. A save of one of
           those files runs again. Any other save outside bin/ forks a
           silent probe that regenerates the manifest as a build would
           and recomputes the keys: a key that differs from the last
           run's (a new file under an input directory, a new target in
           an umbrella, an edited definition) runs again, equal keys do
           nothing. While the inputs are not known -- a target without
           a cache key, a failed run that did not reach every target or
           whose root no longer compiles, --no-cache -- every save
           outside bin/ runs again.
  changed  'watch --changed' collects the paths saved outside bin/ and
           runs the targets 'bin/wtest changed --available' selects for
           them, the selection './wbuild test_changed' makes for a diff.
  check    'watch --check FILE...' answers 'check --json FILE' through
           the memo (wbd_answer_wv2) at the start and after each save of
           a file in FILE's import closure, one notification per batch.

Debounce: a relevant event starts a timer; the run starts once
debounce_ms (100 by default) pass without another one, and at the latest
ten times that after the first. One child per watch at a time: events
that arrive while it runs only set the dirty flags, and when it has
reported the timer is armed again, so a save during a run costs exactly
one more run and the last save is never lost.

Ignored: dot directories (never watched), editor swap and backup files
('.name', 'name~'), and bin/ -- except a file a cache key or an import
closure names, such as a scratch source. An idle watch costs nothing:
the daemon sits in its event loop's poll (the --idle-timeout-ms
interval is paused while a watch is registered) and the client in its
own. */

int wbd_watch_none():
	return 0


int wbd_watch_probe():
	return 1


int wbd_watch_run():
	return 2


# A registered watch keeps the daemon alive, so the idle check's
# interval (the only periodic timer of an idle daemon) is not needed.
void wbd_idle_pause():
	if (wbd_idle_timer != 0):
		event_loop_cancel_timer(wbd_loop, wbd_idle_timer)
		wbd_idle_timer = 0


void wbd_idle_resume():
	wbd_touch()
	if ((wbd_idle_timeout_ms > 0) && (wbd_idle_timer == 0) && (wbd_stopping == 0)):
		wbd_idle_timer = event_loop_add_interval(wbd_loop, 1000, wbd_idle_check, 0)


# Takes ownership of params.
void wbd_watch_notify(wbd_watch* w, char* method, json_value* params):
	if (w.conn == 0):
		json_free(params)
		return
	# (jsonrpc_write_notification frees params.)
	jsonrpc_write_notification(w.conn.fd, method, params)


# Takes the watch out of service and closes its client. A child in
# flight is told to stop; wbd_on_watch_report still reaps it.
void wbd_watch_detach(wbd_watch* w):
	wbd_conn* c = w.conn
	w.conn = 0
	if (w.timer != 0):
		event_loop_cancel_timer(wbd_loop, w.timer)
		w.timer = 0
	if (w.pid > 0): kill(w.pid, sigterm)
	list[wbd_watch*] kept = new list[wbd_watch*]
	for wbd_watch* other in wbd_watches:
		if (other != w): kept.push(other)
	wbd_watches = kept
	if (c != 0):
		c.watch = 0
		wbd_conn_close(c)
	if (wbd_watches.length == 0): wbd_idle_resume()


# Tells the client the watch is over (restart: it should connect again).
void wbd_watch_end(wbd_watch* w, char* reason, int restart):
	if (w.conn == 0): return
	json_value* params = json_object()
	json_object_set(params, c"reason", json_string(reason))
	json_object_set(params, c"restart", json_bool(restart))
	wbd_watch_notify(w, c"watch_end", params)
	wbd_watch_detach(w)


void wbd_watch_end_stopping(wbd_watch* w):
	if (wbd_stale): wbd_watch_end(w, c"the daemon's binary was replaced", 1)
	else: wbd_watch_end(w, c"the daemon stopped", 0)


# The daemon is stopping: every watch without a run in flight ends now.
void wbd_watch_end_idle():
	# (wbd_watch_detach replaces wbd_watches; this pass walks the old list.)
	list[wbd_watch*] all = wbd_watches
	for wbd_watch* w in all:
		if ((w.conn != 0) && ((w.pid == 0) || w.probing)): wbd_watch_end_stopping(w)


# The client hung up (Ctrl-C, or it died).
void wbd_watch_hangup(wbd_conn* c):
	wbd_watch_detach(cast(wbd_watch*, c.watch))


void wbd_watch_fire(int id, void* ctx);


# Starts, or pushes back, the debounce timer. Nothing is armed while a
# child runs: wbd_on_watch_report arms it once the child has reported.
void wbd_watch_arm(wbd_watch* w):
	int now = time_monotonic_ms()
	if (w.burst == 0):
		w.burst = 1
		w.burst_ms = now
	if ((w.conn == 0) || (w.pid != 0) || wbd_stopping): return
	if (w.timer != 0): event_loop_cancel_timer(wbd_loop, w.timer)
	int delay = w.burst_ms + w.debounce_ms * 10 - now
	if (delay > w.debounce_ms): delay = w.debounce_ms
	if (delay < 0): delay = 0
	w.timer = event_loop_add_timer(wbd_loop, delay, wbd_watch_fire, cast(void*, w))


void wbd_watch_saved_clear(wbd_watch* w):
	for char* p in w.saved: free(p)
	w.saved = new list[char*]
	w.saved_set = new map[char*, int]


void wbd_watch_mark(wbd_watch* w, int what, char* path):
	if (what == wbd_watch_none()): return
	if (what == wbd_watch_run()): w.dirty_run = 1
	else: w.dirty_probe = 1
	if ((path != 0) && ((path in w.saved_set) == 0) && (w.saved.length < 4096)):
		char* own = strclone(path)
		w.saved_set[own] = 1
		w.saved.push(own)
	wbd_watch_arm(w)


# An editor's swap and backup files are never a save a watch reacts to,
# unless a closure names one.
int wbd_watch_scratch_name(char* name):
	return (name[0] == '.') || ends_with(name, c"~")


# What a save outside every known input means to a 'watch TARGET...':
# while the inputs are not known it runs; otherwise a probe asks the
# cache keys.
int wbd_watch_unknown_save(wbd_watch* w):
	if (w.loose || (w.planned == 0)): return wbd_watch_run()
	return wbd_watch_probe()


# A file event (wbd_handle_event): path is repo-relative, name its
# basename, bin whether it is under bin/.
void wbd_watch_note_file(char* path, char* name, int mask, int bin):
	for wbd_watch* w in wbd_watches:
		int what = wbd_watch_none()
		int source = ends_with(name, c".w")
		if (w.mode == wbd_watch_check):
			int header = ends_with(name, c".h") || ends_with(name, c".c")
			# A module appearing at P shadows an import that resolved to
			# bin/P (the compiler's fallback root, see wbd_handle_event).
			char* shadow = 0
			if (mask & (IN_CREATE | IN_MOVED_TO())): shadow = strjoin(c"bin/", path)
			for wbd_watch_file* f in w.files:
				int hit = header || (f.loose && source)
				if ((hit == 0) && (path in f.closure)): hit = 1
				if ((hit == 0) && (shadow != 0)):
					if (shadow in f.closure): hit = 1
				if (hit):
					f.dirty = 1
					what = wbd_watch_run()
			if (shadow != 0): free(shadow)
		else if (w.mode == wbd_watch_changed):
			if ((bin == 0) && (wbd_watch_scratch_name(name) == 0)): what = wbd_watch_run()
		else:
			if (path in w.inputs): what = wbd_watch_run()
			else if ((w.manifest_path != 0) && (strcmp(path, w.manifest_path) == 0)):
				what = wbd_watch_unknown_save(w)
			else if ((bin == 0) && (wbd_watch_scratch_name(name) == 0)): what = wbd_watch_unknown_save(w)
		wbd_watch_mark(w, what, path)


int wbd_watch_any_under(map[char*, int] paths, char* prefix, char* shadow):
	for char* path, int present in paths:
		if (starts_with(path, prefix) || starts_with(path, shadow)): return 1
	return 0


# A directory was created, deleted or moved: any path under it may have
# appeared or vanished without an event of its own.
void wbd_watch_note_dir(char* dir, int bin):
	if (wbd_watches.length == 0): return
	char* prefix = strjoin(dir, c"/")
	char* shadow = strjoin(c"bin/", prefix)
	for wbd_watch* w in wbd_watches:
		int what = wbd_watch_none()
		if (w.mode == wbd_watch_check):
			for wbd_watch_file* f in w.files:
				if (f.loose || wbd_watch_any_under(f.closure, prefix, shadow)):
					f.dirty = 1
					what = wbd_watch_run()
		else if (w.mode == wbd_watch_targets):
			if (wbd_watch_any_under(w.inputs, prefix, prefix)): what = wbd_watch_run()
			else if (bin == 0): what = wbd_watch_unknown_save(w)
		wbd_watch_mark(w, what, 0)
	free(prefix)
	free(shadow)


# The inotify queue overflowed: any file may have been saved.
void wbd_watch_note_all():
	for wbd_watch* w in wbd_watches:
		if (w.mode == wbd_watch_changed): continue
		for wbd_watch_file* f in w.files: f.dirty = 1
		wbd_watch_mark(w, wbd_watch_run(), 0)


# bin/wv2 was replaced: every diagnostic may differ.
void wbd_watch_note_compiler():
	for wbd_watch* w in wbd_watches:
		if (w.mode != wbd_watch_check): continue
		for wbd_watch_file* f in w.files: f.dirty = 1
		wbd_watch_mark(w, wbd_watch_run(), 0)


/* ---- watch children (forked like a build's) ---- */

int wbd_target_has_steps(json_value* target):
	json_value* steps = jfield_array(target, c"steps")
	if (steps == 0): return 0
	return json_array_length(steps) > 0


# Does one of the target's compile roots fail 'bin/wv2 deps'? Its cache
# key then covers the declared inputs only, not what the root imports.
int wbd_target_root_failed(json_value* target):
	if ((jfield_array(target, c"inputs") == 0) || (wexec_deps_usable() == 0)): return 0
	list[char*] archs = new list[char*]
	list[char*] roots = new list[char*]
	wexec_deps_collect_roots(target, archs, roots)
	int failed = 0
	for i in range(roots.length):
		deps_entry* entry = wexec_deps_lookup(archs[i], roots[i])
		if (entry.failed): failed = 1
	archs.free()
	roots.free()
	return failed


# After a watch's run, in the child: what the daemon needs to tell which
# later saves concern the watch. "files" are the paths the cache keys
# read (wexec_key_inputs), minus what cannot be watched (outside the
# tree, under a dot directory) and what the closure's own targets
# produce (their inputs are in the list instead); "keys" the key of
# every target that has one; "force" a target with steps and no key
# (wexec runs it every time and nothing says what it reads); "unknown" a
# failed run that left a target unreached or a root that does not
# compile, so the list is not the whole closure.
json_value* wbd_child_plan(int failed):
	json_value* plan = json_object()
	int ok = (wexec_targets != 0) && (wexec_closure != 0)
	if (ok): ok = wexec_closure.length > 0
	json_object_set(plan, c"ok", json_bool(ok))
	if (ok == 0): return plan
	int force = 0
	int unknown = 0
	map[char*, int] produced = new map[char*, int]
	json_value* keys = json_object()
	for char* name in wexec_closure:
		json_value* target = wexec_targets.get(name, 0)
		if (target == 0): continue
		json_value* outputs = jfield_array(target, c"outputs")
		if (outputs != 0):
			for i in range(json_array_length(outputs)):
				json_value* output = json_array_get(outputs, i)
				if (output.type == json_type_string()): produced[output.string_value] = 1
		char* key = wexec_keys.get(name, 0)
		if (key != 0): json_object_set(keys, name, json_string(key))
		if (wexec_started.get(name, 0) == 0):
			if (wexec_finished.get(name, 0) == 0): unknown = 1
		else:
			if ((key == 0) && wbd_target_has_steps(target)): force = 1
			if (failed && wbd_target_root_failed(target)): unknown = 1
	json_value* files = json_array()
	for char* path, int present in wexec_key_inputs:
		char* plain = wbd_strip_dot(path)
		if ((wbd_hash_path_ok(plain) == 0) || (plain in produced) || wexec_is_generated_output(plain)): continue
		json_array_push(files, json_string(plain))
	json_object_set(plan, c"files", files)
	json_object_set(plan, c"keys", keys)
	json_object_set(plan, c"force", json_bool(force))
	json_object_set(plan, c"unknown", json_bool(failed && unknown))
	return plan


# In a probe child: would 'bin/wexec ARGS' compute a cache key that
# differs from the ones the watch's last run reported? Whatever cannot
# be decided (a manifest that no longer loads, an unknown target, a
# target with steps and no key) answers yes, and the run that follows
# shows why. Mirrors wexec_main up to the point where it would execute.
int wbd_probe_would_run(wbd_watch* w):
	deps_cache_path = c"bin/.wexec_deps_cache"
	deps_cache_sha = 1
	char* manifest_path = 0
	list[char*] requested = new list[char*]
	int i = 0
	while (i < w.args.length):
		char* a = w.args[i]
		if ((strcmp(a, c"-f") == 0) && (i + 1 < w.args.length)):
			i = i + 1
			manifest_path = w.args[i]
			wexec_stamp_manifest = manifest_path
		else if (strcmp(a, c"-j") == 0): i = i + 1
		else if (a[0] != '-'): requested.push(a)
		i = i + 1
	if (wexec_load_manifest(manifest_path)): return 1
	# bin/wexec's direct-file rule: '<file>.w' or '<selector> <file>.w'.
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
	if (requested.length == 0): return 1
	if (wexec_targets.get(c"generated", 0) != 0):
		if (wexec_collect_closure(c"generated")): return 1
	for char* name in requested:
		if (wexec_collect_closure(name)): return 1
	int would_run = 0
	for char* name in wexec_closure:
		if (would_run): break
		json_value* target = wexec_targets[name]
		char* key = wexec_cache_key(name, target)
		if (key == 0):
			if (wbd_target_has_steps(target)): would_run = 1
			continue
		wexec_keys[name] = key
		char* before = w.keys.get(name, 0)
		if (before == 0): would_run = 1
		else if (strcmp(before, key) != 0): would_run = 1
	# Closures this pass recomputed are the following run's too.
	if (deps_dirty): deps_cache_save()
	return would_run


# In a 'watch --changed' run child: the targets 'bin/wtest changed
# --available' selects for the saved paths (its stderr goes to the
# client's), appended to the watch's own bin/wexec flags. 0 with *status
# set when the selection failed; an empty selection is flags only.
list[char*] wbd_child_select(wbd_watch* w, list[char*] saved, int* status, int* selected):
	list[char*] tool = new list[char*]
	tool.push(c"--available")
	if (w.manifest_path != 0):
		tool.push(c"-f")
		tool.push(w.manifest_path)
	char** argv = wbd_argv_from(c"bin/wtest", c"changed", tool)
	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_pipe
	opts.stdout_mode = process_pipe
	process* p = process_spawn(c"bin/wtest", argv, opts)
	if (p == 0):
		wbd_err(c"wbuildd watch: cannot run bin/wtest (build it with ./wbuild wtest)\n")
		*status = 127
		return 0
	# The path list goes in on stdin, as 'git diff --name-only | bin/wtest
	# changed' sends it: bin/wtest reads all of it before it prints.
	string_builder* paths = string_new()
	for char* path in saved:
		string_append(paths, path)
		string_append_char(paths, 10)
	write_all(p.stdin_fd, paths.data, paths.length)
	process_close_stdin(p)
	string_free(paths)
	char* text = wbd_read_fd_text(p.stdout_fd)
	int code = process_wait(p)
	if (code != 0):
		wbd_err(c"wbuildd watch: bin/wtest changed failed\n")
		*status = code
		return 0
	list[char*] args = wbd_clone_list(w.args)
	int count = 0
	for char* line in split(text, 10):
		if (line[0] != 0):
			args.push(line)
			count = count + 1
	*selected = count
	return args


# The forked child of a watch: a run ('bin/wexec ARGS' in the client's
# stdio, environment and umask, as wbd_build_child) or a silent probe.
void wbd_watch_child(wbd_watch* w, int probing, list[char*] saved, int report_fd):
	wbd_sigpipe_default()
	if (probing):
		# O_RDWR
		int quiet = open(c"/dev/null", 2, 0)
		dup2(quiet, 0)
		dup2(quiet, 1)
		dup2(quiet, 2)
	else:
		dup2(w.conn.fds[0], 0)
		dup2(w.conn.fds[1], 1)
		dup2(w.conn.fds[2], 2)
	for fd in range(3, 1024):
		if (fd != report_fd): close(fd)
	if (w.mask >= 0): wbd_umask(w.mask)
	environ_ptr = cast(int, w.envp)
	if (probing):
		char* probe_manifest = wbd_child_manifest(w.args)
		int would_run = wbd_probe_would_run(w)
		json_value* probed = wbd_child_report(probe_manifest)
		json_object_set(probed, c"would_run", json_bool(would_run))
		wbd_child_exit(probed, report_fd, 0)
	list[char*] args = w.args
	int status = 0
	int selected = -1
	if (w.mode == wbd_watch_changed):
		selected = 0
		args = wbd_child_select(w, saved, &status, &selected)
	char* manifest_text = 0
	wexec_key_inputs = new map[char*, int]
	if ((args != 0) && (selected != 0)):
		manifest_text = wbd_child_manifest(args)
		char** argv = wbd_argv_from(c"bin/wexec", 0, args)
		status = wexec_main(args.length + 1, cast(int, argv))
	json_value* report = wbd_child_report(manifest_text)
	json_value* run = json_object()
	int total = 0
	if (wexec_closure != 0): total = wexec_closure.length
	json_object_set(run, c"total", json_int(total))
	json_object_set(run, c"completed", json_int(wexec_completed))
	json_object_set(run, c"cached", json_int(wexec_cached))
	json_object_set(run, c"aggregates", json_int(wexec_aggregates))
	json_object_set(run, c"selected", json_int(selected))
	json_object_set(report, c"run", run)
	if (w.mode == wbd_watch_targets): json_object_set(report, c"plan", wbd_child_plan(status != 0))
	wbd_child_exit(report, report_fd, status)


void wbd_on_watch_report(int fd, int revents, void* ctx);


# Forks the watch's next child: a run, or (probing) a probe.
void wbd_watch_fork(wbd_watch* w, int probing):
	if (w.timer != 0):
		event_loop_cancel_timer(wbd_loop, w.timer)
		w.timer = 0
	int now = time_monotonic_ms()
	int latency = 0
	if (w.burst): latency = now - w.burst_ms
	w.dirty_probe = 0
	if (probing == 0):
		w.dirty_run = 0
		w.burst = 0
	wbd_hashes_revalidate()
	int report_read = 0
	int report_write = 0
	if (process_make_pipe(&report_read, &report_write) != 0):
		wbd_watch_end(w, c"cannot create the report pipe", 0)
		return
	wbd_set_cloexec(report_read)
	wbd_set_cloexec(report_write)
	wbd_seq = wbd_seq + 1
	int fork_seq = wbd_seq
	int pid = fork()
	if (pid == 0): wbd_watch_child(w, probing, w.saved, report_write)
	close(report_write)
	if (pid < 0):
		close(report_read)
		wbd_watch_end(w, c"fork failed", 0)
		return
	w.pid = pid
	w.probing = probing
	w.report_fd = report_read
	w.report = string_new()
	w.fork_seq = fork_seq
	w.started_ms = now
	wbd_builds_active = wbd_builds_active + 1
	event_loop_add_fd(wbd_loop, report_read, poll_in, wbd_on_watch_report, cast(void*, w))
	if (probing):
		wbd_watch_probes = wbd_watch_probes + 1
		return
	w.runs = w.runs + 1
	wbd_watch_runs = wbd_watch_runs + 1
	# The client learns the run started, which process to forward its
	# signals to, and what was saved.
	json_value* started = json_object()
	json_object_set(started, c"run", json_int(w.runs))
	json_object_set(started, c"pid", json_int(pid))
	json_object_set(started, c"latency_ms", json_int(latency))
	json_value* names = json_array()
	for i in range(w.saved.length):
		if (i < 8): json_array_push(names, json_string(w.saved[i]))
	json_object_set(started, c"saved", names)
	json_object_set(started, c"saved_count", json_int(w.saved.length))
	wbd_watch_saved_clear(w)
	wbd_watch_notify(w, c"watch_run", started)


void wbd_watch_check_run(wbd_watch* w);


# The debounce timer: the burst is over.
void wbd_watch_fire(int id, void* ctx):
	wbd_watch* w = cast(wbd_watch*, ctx)
	w.timer = 0
	if ((w.conn == 0) || (w.pid != 0)): return
	# An event still queued belongs to this burst: without this the run
	# would start one save behind. (Draining can re-arm the timer; the
	# start below cancels it again.)
	wbd_drain_events()
	if ((w.conn == 0) || (w.pid != 0) || wbd_stopping): return
	if (w.mode == wbd_watch_check): wbd_watch_check_run(w)
	else if (w.dirty_run): wbd_watch_fork(w, 0)
	else if (w.dirty_probe): wbd_watch_fork(w, 1)


# Keeps what a run's child said about its inputs.
void wbd_watch_take_plan(wbd_watch* w, json_value* plan, int status):
	# A failed run may not have reached every target, so what earlier
	# runs learned still stands until one passes.
	if ((status == 0) || (w.planned == 0)): w.inputs = new map[char*, int]
	json_value* files = jfield_array(plan, c"files")
	if (files != 0):
		for i in range(json_array_length(files)):
			json_value* file = json_array_get(files, i)
			if (file.type == json_type_string()):
				if ((file.string_value in w.inputs) == 0): w.inputs[strclone(file.string_value)] = 1
	w.keys = new map[char*, char*]
	json_value* keys = json_object_get(plan, c"keys")
	if ((keys != 0) && (keys.type == json_type_object())):
		for char* name, json_value* key in keys.object_values:
			if (key.type == json_type_string()): w.keys[strclone(name)] = strclone(wbd_json_text(key))
	w.loose = w.no_cache || jfield_flag(plan, c"force") || jfield_flag(plan, c"unknown")
	w.planned = 1


void wbd_watch_ran(wbd_watch* w, json_value* report, int status, int elapsed_ms):
	json_value* done = json_object()
	json_object_set(done, c"run", json_int(w.runs))
	json_object_set(done, c"status", json_int(status))
	json_object_set(done, c"elapsed_ms", json_int(elapsed_ms))
	json_value* plan = 0
	json_value* run = 0
	if ((report != 0) && (report.type == json_type_object())):
		plan = json_object_get(report, c"plan")
		run = json_object_get(report, c"run")
	if ((run != 0) && (run.type == json_type_object())):
		json_object_set(done, c"total", json_int(jfield_int(run, c"total", -1)))
		json_object_set(done, c"completed", json_int(jfield_int(run, c"completed", 0)))
		json_object_set(done, c"cached", json_int(jfield_int(run, c"cached", 0)))
		json_object_set(done, c"aggregates", json_int(jfield_int(run, c"aggregates", 0)))
		json_object_set(done, c"selected", json_int(jfield_int(run, c"selected", -1)))
	if ((plan != 0) && (plan.type == json_type_object()) && jfield_flag(plan, c"ok")):
		wbd_watch_take_plan(w, plan, status)
	wbd_watch_notify(w, c"watch_done", done)


void wbd_on_watch_report(int fd, int revents, void* ctx):
	wbd_watch* w = cast(wbd_watch*, ctx)
	char* buf = cast(char*, malloc(65536))
	int n = read(fd, buf, 65536)
	if (n > 0): string_append_bytes(w.report, buf, n)
	free(buf)
	if ((n > 0) || (n == -11) || (n == -4)): return
	# EOF: the child is exiting. Events it caused itself are applied
	# first; with w.pid still set they only mark the watch dirty.
	event_loop_remove_fd(wbd_loop, fd)
	close(fd)
	wbd_drain_events()
	int raw = 0
	wait4(w.pid, &raw, 0, 0)
	int status = process_decode_status(raw)
	int probing = w.probing
	w.pid = 0
	json_value* report = json_parse(w.report.data)
	wbd_merge_report(w.fork_seq, report)
	string_free(w.report)
	w.report = 0
	wbd_builds_active = wbd_builds_active - 1
	if (wbd_builds_active == 0):
		wbd_touched = new map[char*, int]
		wbd_touched_dirs = new list[char*]
		wbd_touched_dir_seqs = new list[int]
	wbd_touch()
	int now = time_monotonic_ms()
	if ((w.conn != 0) && probing):
		# No answer (the probe died) counts as yes.
		int would_run = 1
		if ((report != 0) && (report.type == json_type_object())):
			if (json_object_has(report, c"would_run")): would_run = jfield_flag(report, c"would_run")
		if (would_run && (wbd_stopping == 0)): wbd_watch_fork(w, 0)
		else if ((w.dirty_run == 0) && (w.dirty_probe == 0)):
			# Nothing a cache key reads changed.
			wbd_watch_saved_clear(w)
			w.burst = 0
	else if (w.conn != 0): wbd_watch_ran(w, report, status, now - w.started_ms)
	if (report != 0): json_free(report)
	if (wbd_stopping):
		if (w.conn != 0): wbd_watch_end_stopping(w)
		wbd_begin_stop()
		return
	# Saves that arrived while the child ran: once more, after a quiet
	# period that starts now.
	if ((w.conn != 0) && (w.pid == 0) && (w.dirty_run || w.dirty_probe)):
		w.burst_ms = now
		wbd_watch_arm(w)


/* ---- watch --check ---- */

void wbd_watch_severities(char* text, int* errors, int* warnings):
	for char* line in split(text, 10):
		if (line[0] != '{'): continue
		json_value* record = json_parse(line)
		if (record == 0): continue
		char* severity = 0
		if (record.type == json_type_object()): severity = jfield_string(record, c"severity")
		if (severity != 0):
			if (strcmp(severity, c"error") == 0): *errors = *errors + 1
			else if (strcmp(severity, c"warning") == 0): *warnings = *warnings + 1
		json_free(record)


# One batch: 'check --json FILE' through the memo, and FILE's closure
# for the next save.
void wbd_watch_check_file(wbd_watch* w, wbd_watch_file* f, int latency_ms):
	int started = time_monotonic_ms()
	list[char*] args = new list[char*]
	args.push(c"--json")
	for char* a in w.args: args.push(a)
	args.push(f.path)
	json_value* answer = wbd_answer_wv2(c"check", args)
	# The closure is the memoized deps answer the check ran beside. None
	# (FILE does not compile, or reads a file outside the tree) keeps the
	# last known one and re-checks on any source save.
	list[char*] deps_args = 0
	char* deps_key = wbd_deps_key(args, &deps_args)
	wbd_entry* known = 0
	if (deps_key != 0):
		known = wbd_lookup(deps_key)
		free(deps_key)
	wbd_free_list(deps_args)
	args.free()
	if (known != 0):
		f.closure = new map[char*, int]
		for char* p in known.closure: f.closure[strclone(p)] = 1
		f.loose = 0
	else: f.loose = 1
	f.closure[f.path] = 1
	w.runs = w.runs + 1
	wbd_watch_runs = wbd_watch_runs + 1
	json_value* batch = json_object()
	json_object_set(batch, c"file", json_string(f.path))
	json_object_set(batch, c"run", json_int(w.runs))
	int errors = 0
	int warnings = 0
	json_value* error = json_object_get(answer, c"error")
	if (error != 0):
		# The check itself could not be run (a flag the daemon refuses,
		# bin/wv2 missing or timed out).
		string_builder* note = string_new()
		string_append(note, c"wbuildd watch: ")
		if (error.type == json_type_string()): string_append(note, wbd_json_text(error))
		string_append_char(note, 10)
		json_object_set(batch, c"stdout", json_string(c""))
		json_object_set(batch, c"stderr", json_string(note.data))
		json_object_set(batch, c"status", json_int(-1))
		json_object_set(batch, c"cached", json_bool(0))
		string_free(note)
	else:
		char* out = wbd_json_text(json_object_get(answer, c"stdout"))
		wbd_watch_severities(out, &errors, &warnings)
		json_object_set(batch, c"stdout", json_string(out))
		json_object_set(batch, c"stderr", json_string(wbd_json_text(json_object_get(answer, c"stderr"))))
		json_object_set(batch, c"status", json_int(jfield_int(answer, c"status", -1)))
		json_object_set(batch, c"cached", json_bool(jfield_flag(answer, c"cached")))
	json_object_set(batch, c"errors", json_int(errors))
	json_object_set(batch, c"warnings", json_int(warnings))
	json_object_set(batch, c"elapsed_ms", json_int(time_monotonic_ms() - started))
	json_object_set(batch, c"latency_ms", json_int(latency_ms))
	json_free(answer)
	wbd_watch_notify(w, c"watch_check", batch)


# Checks every FILE a save reached. The compiler runs inside this call,
# as it does for a check request (the daemon is single-threaded); saves
# that arrive meanwhile are seen by the loop afterwards and start the
# next batch.
void wbd_watch_check_run(wbd_watch* w):
	if (w.timer != 0):
		event_loop_cancel_timer(wbd_loop, w.timer)
		w.timer = 0
	int latency = 0
	if (w.burst): latency = time_monotonic_ms() - w.burst_ms
	w.burst = 0
	w.dirty_run = 0
	w.dirty_probe = 0
	wbd_watch_saved_clear(w)
	for wbd_watch_file* f in w.files:
		if (w.conn == 0): return
		if (f.dirty == 0): continue
		f.dirty = 0
		wbd_watch_check_file(w, f, latency)


/* ---- the watch request ---- */

void wbd_start_watch(wbd_conn* c, json_value* message):
	wbd_requests = wbd_requests + 1
	wbd_touch()
	wbd_drain_events()
	json_value* id = json_object_get(message, c"id")
	json_value* params = json_object_get(message, c"params")
	char* why = 0
	list[char*] args = wbd_request_args(params, &why)
	if (args == 0):
		wbd_build_refuse(c, id, why)
		return
	if (wbd_stopping):
		wbd_build_refuse(c, id, c"daemon is stopping")
		return
	if (c.building || (c.watch != 0) || (c.fds.length != 3)):
		wbd_build_refuse(c, id, c"a watch needs the client's stdin, stdout and stderr descriptors")
		return
	int mode = -1
	char* mode_name = jfield_string(params, c"mode")
	if (mode_name != 0):
		if (strcmp(mode_name, c"targets") == 0): mode = wbd_watch_targets
		else if (strcmp(mode_name, c"changed") == 0): mode = wbd_watch_changed
		else if (strcmp(mode_name, c"check") == 0): mode = wbd_watch_check
	json_value* env = jfield_array(params, c"env")
	json_value* files = jfield_array(params, c"files")
	if ((mode < 0) || (env == 0) || ((mode == wbd_watch_check) && (files == 0))):
		wbd_build_refuse(c, id, c"malformed watch request")
		return
	# The request is freed when this returns; the watch outlives it.
	char** envp = strv_new(json_array_length(env))
	for i in range(json_array_length(env)):
		json_value* entry = json_array_get(env, i)
		if (entry.type == json_type_string()): strv_set(envp, i, strclone(wbd_json_text(entry)))
		else: strv_set(envp, i, c"")
	wbd_watch* w = new wbd_watch()
	w.conn = c
	w.mode = mode
	w.args = wbd_clone_list(args)
	w.envp = envp
	w.mask = -1
	json_value* umask_value = json_object_get(params, c"umask")
	if ((umask_value != 0) && (umask_value.type == json_type_int())): w.mask = umask_value.int_value
	w.debounce_ms = jfield_int(params, c"debounce_ms", 100)
	if (w.debounce_ms < 0): w.debounce_ms = 0
	if (w.debounce_ms > 60000): w.debounce_ms = 60000
	w.manifest_path = 0
	w.no_cache = 0
	for i in range(w.args.length):
		if ((strcmp(w.args[i], c"-f") == 0) && (i + 1 < w.args.length)): w.manifest_path = wbd_strip_dot(w.args[i + 1])
		if (strcmp(w.args[i], c"--no-cache") == 0): w.no_cache = 1
	w.inputs = new map[char*, int]
	w.keys = new map[char*, char*]
	w.planned = 0
	w.loose = w.no_cache
	w.files = new list[wbd_watch_file*]
	w.saved = new list[char*]
	w.saved_set = new map[char*, int]
	w.dirty_run = 0
	w.dirty_probe = 0
	w.timer = 0
	w.burst = 0
	w.burst_ms = 0
	w.pid = 0
	w.probing = 0
	w.report_fd = -1
	w.report = 0
	w.fork_seq = 0
	w.started_ms = 0
	# A client that connects again (its daemon was replaced) keeps counting.
	w.runs = jfield_int(params, c"runs", 0)
	if (w.runs < 0): w.runs = 0
	if (mode == wbd_watch_check):
		for i in range(json_array_length(files)):
			json_value* file = json_array_get(files, i)
			if (file.type != json_type_string()): continue
			wbd_watch_file* f = new wbd_watch_file()
			f.path = strclone(wbd_strip_dot(wbd_json_text(file)))
			f.closure = new map[char*, int]
			f.closure[f.path] = 1
			f.loose = 1
			f.dirty = 1
			w.files.push(f)
	c.watch = cast(void*, w)
	wbd_watches.push(w)
	wbd_idle_pause()
	json_value* started = json_object()
	json_object_set(started, c"mode", json_string(mode_name))
	json_object_set(started, c"debounce_ms", json_int(w.debounce_ms))
	wbd_watch_notify(w, c"watch_started", started)
	# 'watch TARGET...' runs once right away and 'watch --check' prints
	# each FILE's first batch; 'watch --changed' waits for a save.
	if (mode == wbd_watch_targets): wbd_watch_fork(w, 0)
	else if (mode == wbd_watch_check): wbd_watch_check_run(w)


# SIGPIPE -> SIG_IGN, so a client that disconnects mid-answer costs an
# EPIPE, not the daemon. struct sigaction is {handler, flags, restorer,
# mask...}; SIG_IGN needs no restorer on either word size.
void wbd_ignore_sigpipe():
	int* act = cast(int*, malloc(5 * __word_size__))
	act[0] = 1
	act[1] = 0
	act[2] = 0
	act[3] = 0
	act[4] = 0
	rt_sigaction(13, act, 0)
	free(act)


# The basename of our own executable when it lives in <root>/bin/, so
# inotify can tell the daemon its binary was rebuilt.
char* wbd_find_self_name():
	char* buf = cast(char*, malloc(4096))
	int n = file_readlink(c"/proc/self/exe", buf, 4095)
	if (n <= 0): return 0
	buf[n] = 0
	char* bin_dir = strjoin(wbd_root, c"/bin/")
	if (starts_with(buf, bin_dir) == 0): return 0
	char* name = buf + strlen(bin_dir)
	if (contains(name, c"/")): return 0
	return strclone(name)


struct wbd_serve_options:
	int prewarm
	int refresh
	char* prewarm_manifest
	char* log_path
	int detach
	int idle_timeout_ms


int wbd_serve(wbd_serve_options* o):
	if (o.log_path != 0):
		# O_WRONLY | O_CREAT | O_APPEND
		int log_fd = open(o.log_path, 1 | 64 | 1024, 420)
		if (log_fd >= 0):
			dup2(log_fd, 1)
			dup2(log_fd, 2)
			close(log_fd)
	if (o.detach):
		# setsid: leave the starting shell's session so its hangup
		# does not take the daemon down (x86 66, x64 112).
		if (__word_size__ == 8): syscall(112, 0, 0, 0)
		else: syscall(66, 0, 0, 0)
	wbd_ignore_sigpipe()
	wbd_root = wbd_cwd()
	wbd_started_ms = time_monotonic_ms()
	wbd_cache = new list[wbd_entry*]
	wbd_conns = new list[wbd_conn*]
	wbd_touched = new map[char*, int]
	wbd_touched_dirs = new list[char*]
	wbd_touched_dir_seqs = new list[int]
	wbd_hashes_clear()
	wbd_graph_reset()
	wbd_refresh_queue = new list[wbd_refresh*]
	wbd_watches = new list[wbd_watch*]
	wbd_refresh_enabled = o.refresh
	wbd_prewarm_enabled = o.prewarm
	wbd_prewarm_manifest = o.prewarm_manifest
	wbd_self_name = wbd_find_self_name()
	wbd_loop = event_loop_new()
	wbd_server = jsonrpc_server_new()
	jsonrpc_register(wbd_server, c"check", wbd_handle_check)
	jsonrpc_register(wbd_server, c"deps", wbd_handle_deps)
	jsonrpc_register(wbd_server, c"symbols", wbd_handle_symbols)
	jsonrpc_register(wbd_server, c"defhash", wbd_handle_defhash)
	jsonrpc_register(wbd_server, c"test_changed", wbd_handle_test_changed)
	jsonrpc_register(wbd_server, c"affected", wbd_handle_affected)
	jsonrpc_register(wbd_server, c"status", wbd_handle_status)
	jsonrpc_register(wbd_server, c"shutdown", wbd_handle_shutdown)
	mkdir(c"bin", 493)
	int listen_fd = socket_listen_unix_path(wbd_socket_path, 16)
	if (listen_fd < 0):
		wbd_err2(c"wbuildd: cannot listen on ", wbd_socket_path)
		return 1
	wbd_set_cloexec(listen_fd)
	wbd_listen_fd = listen_fd
	wbd_inotify_fd = -1
	wbd_rewatch()
	if (wbd_inotify_fd < 0):
		wbd_err(c"wbuildd: inotify unavailable (Linux only)\n")
		close(listen_fd)
		unlink(wbd_socket_path)
		return 1
	wbd_server.running = 1
	event_loop_add_fd(wbd_loop, listen_fd, poll_in, wbd_on_listener, 0)
	wbd_prewarm_schedule(0)
	wbd_idle_timeout_ms = o.idle_timeout_ms
	wbd_touch()
	wbd_idle_resume()
	string_builder* banner = string_new()
	string_append(banner, c"wbuildd: serving ")
	string_append(banner, wbd_root)
	string_append(banner, c" on ")
	string_append(banner, wbd_socket_path)
	string_append(banner, c" (pid ")
	string_append_int(banner, getpid())
	string_append(banner, c", ")
	string_append_int(banner, wbd_watch_count)
	string_append(banner, c" directories watched)\n")
	wbd_err(banner.data)
	string_free(banner)
	event_loop_run(wbd_loop)
	wbd_refresh_abort()
	if (wbd_prewarm_proc != 0):
		process_kill(wbd_prewarm_proc, sigterm)
		wbd_prewarm_wait()
	if (wbd_listen_fd >= 0):
		close(wbd_listen_fd)
		unlink(wbd_socket_path)
	wbd_err(c"wbuildd: stopped\n")
	return 0


/* ---- client ---- */

int wbd_connect():
	return socket_connect_unix_path(wbd_socket_path)


int wbd_connect_client();


# One request/response round trip on a fresh connection. Returns the
# owned "result" member, or 0 on any transport or protocol failure.
json_value* wbd_call(int fd, char* method, json_value* params):
	if (jsonrpc_write_request(fd, 1, method, params) < 0): return 0
	frame_reader* reader = frame_reader_new(fd)
	json_value* response = jsonrpc_read_message(reader)
	frame_reader_free(reader)
	if (response == 0): return 0
	if (response.type != json_type_object()):
		json_free(response)
		return 0
	json_value* result = json_object_get(response, c"result")
	if (result == 0):
		json_free(response)
		return 0
	json_value* owned = json_clone(result)
	json_free(response)
	return owned


json_value* wbd_call_simple(char* method):
	int fd = wbd_connect()
	if (fd < 0): return 0
	json_value* result = wbd_call(fd, method, json_object())
	close(fd)
	return result


# Runs the one-shot command in place of the daemon. With stdin_text 0
# the process is replaced (execve), so stdio, status and signals are
# exactly the one-shot command's; with already-consumed stdin the text
# is replayed through a pipe.
int wbd_oneshot(char* tool, char* sub, list[char*] args, char* stdin_text):
	char** argv = wbd_argv_from(tool, sub, args)
	if (stdin_text == 0):
		execve(tool, argv, env_current())
		wbd_err2(c"wbuildd: cannot run ", tool)
		return 127
	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_pipe
	process* p = process_spawn(tool, argv, opts)
	if (p == 0):
		wbd_err2(c"wbuildd: cannot run ", tool)
		return 127
	write_all(p.stdin_fd, stdin_text, strlen(stdin_text))
	process_close_stdin(p)
	return process_wait(p)


# Does a 'changed' argument list name any paths (or a range) itself?
# If not, bin/wtest reads them from stdin.
int wbd_changed_has_paths(list[char*] args):
	int i = 0
	while (i < args.length):
		char* a = args[i]
		if (strcmp(a, c"-f") == 0): i = i + 1
		else if (a[0] != '-'): return 1
		i = i + 1
	return 0


char* wbd_read_stdin():
	string_builder* s = string_new()
	char* buf = cast(char*, malloc(65536))
	int n = read(0, buf, 65536)
	while (n > 0):
		string_append_bytes(s, buf, n)
		n = read(0, buf, 65536)
	free(buf)
	char* text = s.data
	free(s)
	return text


int wbd_no_daemon
int wbd_require_daemon


int wbd_unreachable(char* why, char* tool, char* sub, list[char*] args, char* stdin_text):
	if (wbd_require_daemon):
		wbd_err2(c"wbuildd: daemon required but unavailable: ", why)
		return 2
	return wbd_oneshot(tool, sub, args, stdin_text)


int wbd_query(char* method, char* tool, char* sub, list[char*] args):
	if (wbd_no_daemon): return wbd_oneshot(tool, sub, args, 0)
	int reads_stdin = 0
	if (strcmp(method, c"test_changed") == 0):
		for char* a in args:
			if (strcmp(a, c"--run") == 0):
				return wbd_unreachable(c"--run is not served by the daemon", tool, sub, args, 0)
		reads_stdin = wbd_changed_has_paths(args) == 0
	int fd = wbd_connect_client()
	if (fd < 0): return wbd_unreachable(c"no daemon is listening", tool, sub, args, 0)
	char* stdin_text = 0
	if (reads_stdin): stdin_text = wbd_read_stdin()
	json_value* params = json_object()
	json_object_set(params, c"protocol", json_int(wbd_protocol))
	char* cwd = wbd_cwd()
	json_object_set(params, c"cwd", json_string(cwd))
	free(cwd)
	json_value* list_json = json_array()
	for char* a in args: json_array_push(list_json, json_string(a))
	json_object_set(params, c"args", list_json)
	if (stdin_text != 0): json_object_set(params, c"stdin", json_string(stdin_text))
	# jsonrpc_write_request (inside wbd_call) frees params.
	json_value* result = wbd_call(fd, method, params)
	close(fd)
	if ((result == 0) || (result.type != json_type_object())):
		return wbd_unreachable(c"malformed response", tool, sub, args, stdin_text)
	json_value* error = json_object_get(result, c"error")
	if (error != 0):
		char* message = c"error response"
		if (error.type == json_type_string()): message = strclone(error.string_value)
		json_free(result)
		return wbd_unreachable(message, tool, sub, args, stdin_text)
	json_value* out = json_object_get(result, c"stdout")
	json_value* err = json_object_get(result, c"stderr")
	json_value* status = json_object_get(result, c"status")
	if ((out == 0) || (err == 0) || (status == 0) || (out.type != json_type_string()) || (err.type != json_type_string()) || (status.type != json_type_int())):
		json_free(result)
		return wbd_unreachable(c"malformed response", tool, sub, args, stdin_text)
	write_all(1, out.string_value, strlen(out.string_value))
	write_all(2, err.string_value, strlen(err.string_value))
	int code = status.int_value
	json_free(result)
	return code


int wbd_status_main(list[char*] args):
	int as_json = 0
	for char* a in args:
		if (strcmp(a, c"--json") == 0): as_json = 1
	json_value* result = wbd_call_simple(c"status")
	if (result == 0):
		wbd_err(c"wbuildd: not running\n")
		return 1
	if (as_json):
		char* text = json_stringify(result)
		wbd_out(text)
		wbd_out(c"\n")
		free(text)
		json_free(result)
		return 0
	string_builder* s = string_new()
	string_append(s, c"wbuildd: running (pid ")
	string_append_int(s, jfield_int(result, c"pid", 0))
	string_append(s, c")\nroot: ")
	json_value* root = json_object_get(result, c"root")
	if ((root != 0) && (root.type == json_type_string())): string_append(s, root.string_value)
	string_append(s, c"\nsocket: ")
	string_append(s, wbd_socket_path)
	string_append(s, c"\nuptime_ms: ")
	string_append_int(s, jfield_int(result, c"uptime_ms", 0))
	string_append(s, c"\ncached_entries: ")
	string_append_int(s, jfield_int(result, c"cached_entries", 0))
	string_append(s, c"\nrequests: ")
	string_append_int(s, jfield_int(result, c"requests", 0))
	string_append(s, c"\nhits: ")
	string_append_int(s, jfield_int(result, c"hits", 0))
	string_append(s, c"\nmisses: ")
	string_append_int(s, jfield_int(result, c"misses", 0))
	string_append(s, c"\ninvalidations: ")
	string_append_int(s, jfield_int(result, c"invalidations", 0))
	string_append(s, c"\nwatched_dirs: ")
	string_append_int(s, jfield_int(result, c"watched_dirs", 0))
	string_append(s, c"\nprewarm: ")
	json_value* prewarm = json_object_get(result, c"prewarm")
	if ((prewarm != 0) && (prewarm.type == json_type_string())):
		string_append(s, prewarm.string_value)
	string_append(s, c"\n")
	wbd_out(s.data)
	string_free(s)
	json_free(result)
	return 0


# 'affected PATH...' asks the running daemon (it never starts one: a new
# daemon has nothing memoized to affect).
int wbd_affected_main(list[char*] args):
	int fd = wbd_connect()
	if (fd < 0):
		wbd_err(c"wbuildd: not running\n")
		return 1
	json_value* params = json_object()
	json_object_set(params, c"protocol", json_int(wbd_protocol))
	char* cwd = wbd_cwd()
	json_object_set(params, c"cwd", json_string(cwd))
	free(cwd)
	json_value* list_json = json_array()
	for char* a in args: json_array_push(list_json, json_string(a))
	json_object_set(params, c"args", list_json)
	json_value* result = wbd_call(fd, c"affected", params)
	close(fd)
	if ((result == 0) || (result.type != json_type_object())):
		wbd_err(c"wbuildd: malformed response\n")
		return 1
	json_value* out = json_object_get(result, c"stdout")
	if ((out == 0) || (out.type != json_type_string())):
		json_value* error = json_object_get(result, c"error")
		if ((error != 0) && (error.type == json_type_string())): wbd_err2(c"wbuildd: ", error.string_value)
		else: wbd_err(c"wbuildd: malformed response\n")
		json_free(result)
		return 1
	if (out.string_value != 0): wbd_out(out.string_value)
	json_free(result)
	return 0


int wbd_stop_main():
	json_value* result = wbd_call_simple(c"shutdown")
	if (result == 0):
		wbd_err(c"wbuildd: not running\n")
		return 0
	json_free(result)
	# Wait until the listener is gone so a following 'start' binds cleanly.
	for waited in range(0, 10000, 50):
		int fd = wbd_connect()
		if (fd < 0):
			wbd_out(c"wbuildd: stopped\n")
			return 0
		close(fd)
		process_sleep_ms(50)
	wbd_err(c"wbuildd: daemon did not stop within 10s\n")
	return 1


char* wbd_self_path(char* argv0):
	char* buf = cast(char*, malloc(4096))
	int n = file_readlink(c"/proc/self/exe", buf, 4095)
	if (n <= 0):
		return argv0
	buf[n] = 0
	return buf


# Spawns 'serve --detach' with o's options; the process handle, or 0.
process* wbd_spawn_daemon(char* argv0, wbd_serve_options* o):
	char* self = wbd_self_path(argv0)
	list[char*] argv_list = new list[char*]
	argv_list.push(self)
	argv_list.push(c"--socket")
	argv_list.push(wbd_socket_path)
	argv_list.push(c"serve")
	argv_list.push(c"--detach")
	argv_list.push(c"--log")
	argv_list.push(o.log_path)
	if (o.refresh == 0): argv_list.push(c"--no-refresh")
	if (o.prewarm == 0): argv_list.push(c"--no-prewarm")
	else if (o.prewarm_manifest != 0):
		argv_list.push(c"--prewarm-manifest")
		argv_list.push(o.prewarm_manifest)
	if (o.idle_timeout_ms > 0):
		argv_list.push(c"--idle-timeout-ms")
		argv_list.push(itoa(o.idle_timeout_ms))
	char** argv = strv_new(argv_list.length)
	int i = 0
	while (i < argv_list.length):
		strv_set(argv, i, argv_list[i])
		i = i + 1
	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_null
	opts.stdout_mode = process_null
	opts.stderr_mode = process_null
	process* p = process_spawn(self, argv, opts)
	free(cast(char*, opts))
	free(cast(char*, argv))
	return p


int wbd_start_main(char* argv0, wbd_serve_options* o):
	int probe = wbd_connect()
	if (probe >= 0):
		close(probe)
		wbd_out(c"wbuildd: already running\n")
		return 0
	process* p = wbd_spawn_daemon(argv0, o)
	if (p == 0):
		wbd_err(c"wbuildd: cannot spawn the daemon\n")
		return 1
	for waited in range(0, 15000, 50):
		int fd = wbd_connect()
		if (fd >= 0):
			close(fd)
			string_builder* s = string_new()
			string_append(s, c"wbuildd: started (pid ")
			string_append_int(s, p.pid)
			string_append(s, c", log ")
			string_append(s, o.log_path)
			string_append(s, c")\n")
			wbd_out(s.data)
			string_free(s)
			return 0
		if (process_try_wait(p) != process_status_running):
			wbd_err2(c"wbuildd: daemon exited during startup; see ", o.log_path)
			return 1
		process_sleep_ms(50)
	wbd_err(c"wbuildd: daemon did not answer within 15s\n")
	return 1


/* ---- auto-start and the build client ---- */

int wbd_no_autostart
char* wbd_argv0


char* wbd_default_log():
	if (strcmp(wbd_socket_path, c"bin/.wbuildd.sock") == 0): return c"bin/.wbuildd.log"
	return strjoin(wbd_socket_path, c".log")


int wbd_env_is(char* name, char* value):
	char* text = env_get(name)
	if (text == 0): return 0
	return strcmp(text, value) == 0


# The client's connection: the running daemon, or else one this client
# starts (§2.2). Silent either way -- a query's output must stay exactly
# the one-shot command's -- and -1 means "fall back".
int wbd_connect_client():
	int fd = wbd_connect()
	if (fd >= 0):
		return fd
	if (wbd_no_autostart || wbd_env_is(c"WBUILDD_AUTOSTART", c"0")): return -1
	# Only from a checkout root: never watch an arbitrary tree.
	int probe = open(c"build.base.json", 0, 0)
	if (probe < 0): return -1
	close(probe)
	wbd_serve_options* o = new wbd_serve_options()
	o.prewarm = wbd_env_is(c"WBUILDD_PREWARM", c"0") == 0
	o.refresh = wbd_env_is(c"WBUILDD_REFRESH", c"0") == 0
	o.prewarm_manifest = 0
	o.log_path = wbd_default_log()
	o.detach = 1
	o.idle_timeout_ms = 3600000
	char* idle = env_get(c"WBUILDD_IDLE_TIMEOUT_MS")
	if ((idle != 0) && (atoi(idle) > 0)): o.idle_timeout_ms = atoi(idle)
	process* p = wbd_spawn_daemon(wbd_argv0, o)
	if (p == 0): return -1
	for waited in range(0, 15000, 20):
		fd = wbd_connect()
		if (fd >= 0):
			return fd
		if (process_try_wait(p) != process_status_running):
			# Lost a start race to another client's daemon, or failed
			# (see the log): one last look, then fall back.
			return wbd_connect()
		process_sleep_ms(20)
	return -1


int wbd_build_pid


# SIGINT/SIGTERM/SIGHUP reach the build child, whose wexec handler
# kills its workers' process groups and exits 128+signal -- the status
# the daemon then reports back, as a one-shot run would have exited.
void wbd_forward_signal(int sig):
	if (wbd_build_pid > 0): kill(wbd_build_pid, sig)


# 'build ARGS' == 'bin/wexec ARGS', run by the daemon in this process's
# own stdin/stdout/stderr.
int wbd_build_main(list[char*] args):
	char* tool = c"bin/wexec"
	if (wbd_no_daemon): return wbd_oneshot(tool, 0, args, 0)
	for k in range(3):
		# F_GETFD: all three standard descriptors must exist to be passed.
		if (sys_fcntl(k, 1, 0) < 0):
			return wbd_unreachable(c"a standard descriptor is closed", tool, 0, args, 0)
	int fd = wbd_connect_client()
	if (fd < 0): return wbd_unreachable(c"no daemon is listening", tool, 0, args, 0)
	json_value* params = json_object()
	json_object_set(params, c"protocol", json_int(wbd_protocol))
	char* cwd = wbd_cwd()
	json_object_set(params, c"cwd", json_string(cwd))
	free(cwd)
	json_value* list_json = json_array()
	for char* a in args: json_array_push(list_json, json_string(a))
	json_object_set(params, c"args", list_json)
	json_value* env = json_array()
	char** envp = env_current()
	int e = 0
	while (e < env_vector_count(envp)):
		json_array_push(env, json_string(strv_get(envp, e)))
		e = e + 1
	json_object_set(params, c"env", env)
	int mask = wbd_umask(0)
	wbd_umask(mask)
	json_object_set(params, c"umask", json_int(mask))
	json_value* request = jsonrpc_request_new(1, c"build", params)
	char* body = json_stringify(request)
	string_builder* frame = string_new()
	string_append(frame, c"Content-Length: ")
	string_append_int(frame, strlen(body))
	string_append(frame, c"\r\n\r\n")
	string_append(frame, body)
	int* stdio = cast(int*, malloc(3 * __word_size__))
	stdio[0] = 0
	stdio[1] = 1
	stdio[2] = 2
	int sent = unix_send_fds(fd, frame.data, frame.length, stdio, 3)
	if ((sent > 0) && (sent < frame.length)):
		if (write_all(fd, frame.data + sent, frame.length - sent) < 0): sent = -1
	if (sent <= 0):
		close(fd)
		return wbd_unreachable(c"could not send the build request", tool, 0, args, 0)
	frame_reader* reader = frame_reader_new(fd)
	int started = 0
	while (1):
		int length = 0
		char* message_text = frame_take_buffered_message(reader, &length)
		if (message_text == 0):
			if (reader.error): break
			int count = frame_reader_fill(reader)
			# EINTR: a signal was forwarded; keep waiting for the answer.
			if (count == -4): continue
			if (count <= 0): break
			continue
		json_value* message = json_parse(message_text)
		free(message_text)
		if ((message == 0) || (message.type != json_type_object())): break
		json_value* method = json_object_get(message, c"method")
		if ((method != 0) && (method.type == json_type_string()) && (strcmp(method.string_value, c"build_started") == 0)):
			json_value* started_params = json_object_get(message, c"params")
			wbd_build_pid = jfield_int(started_params, c"pid", 0)
			if (started == 0):
				started = 1
				wexec_install_termination_handler(cast(int, wbd_forward_signal))
			continue
		json_value* result = json_object_get(message, c"result")
		if ((result == 0) || (result.type != json_type_object())): break
		json_value* status = json_object_get(result, c"status")
		if ((status != 0) && (status.type == json_type_int())):
			close(fd)
			return status.int_value
		json_value* error = json_object_get(result, c"error")
		if ((error != 0) && (error.type == json_type_string()) && (started == 0)):
			close(fd)
			return wbd_unreachable(strclone(error.string_value), tool, 0, args, 0)
		break
	close(fd)
	if (started):
		# The build ran (its output already reached our stdout/stderr);
		# running it again one-shot would repeat it. Report, don't retry.
		wbd_err(c"wbuildd: lost the daemon before the build reported its status\n")
		return 1
	return wbd_unreachable(c"malformed response", tool, 0, args, 0)


/* ---- the watch client ----

'bin/wbuildd watch ...' sends one 'watch' request (with this process's
stdin, stdout and stderr, as a build does) and then prints what the
daemon reports: a run's own output arrives straight from the run's
child, so the client adds only a 'run N' note on stderr when a run
starts and one status line on stdout when it ends; a 'watch --check'
batch arrives as text and is followed by its terminator record. The
client blocks in poll on the socket and a self-pipe its signal handler
writes to, so an idle watch uses no CPU and a signal is never missed
between the check and the wait. */

struct wbd_watch_options:
	int mode
	list[char*] args     # bin/wexec's arguments (targets, changed) or bin/wv2 check's flags
	list[char*] files    # watch --check: the FILEs
	int debounce_ms
	int once_after       # test aid: exit after this many runs (0 = until stopped)


int wbd_watch_signal       # the signal that asked the watch to stop, 0 = none
int wbd_watch_signals      # how many arrived: a second one does not wait for the run
int wbd_watch_run_pid      # the run in flight, for forwarding it
int wbd_watch_wake_fd      # the self-pipe's write end
int wbd_watch_seen         # runs (or check batches) printed so far


# Async-signal context: word writes and plain syscalls only.
void wbd_watch_on_signal(int sig):
	wbd_watch_signal = sig
	wbd_watch_signals = wbd_watch_signals + 1
	if (wbd_watch_run_pid > 0): kill(wbd_watch_run_pid, sig)
	write(wbd_watch_wake_fd, c"!", 1)


void wbd_watch_usage():
	wbd_err(c"usage: wbuildd watch [-f M] [-j N] [--keep-going] [--no-cache] [--ordered-output] TARGET...\n")
	wbd_err(c"       wbuildd watch --changed [-f M] [-j N] [--keep-going] [--ordered-output]\n")
	wbd_err(c"       wbuildd watch --check [ARCH] [--lint ...] FILE.w...\n")
	wbd_err(c"  each form also takes --debounce-ms N (default 100)\n")
	wbd_err(c"  runs once, then again on each save that concerns it; Ctrl-C ends it (the daemon stays)\n")


# The command line after 'watch', or 0 after printing the usage.
wbd_watch_options* wbd_watch_parse(list[char*] rest):
	wbd_watch_options* o = new wbd_watch_options()
	o.mode = wbd_watch_targets
	o.args = new list[char*]
	o.files = new list[char*]
	o.debounce_ms = 100
	o.once_after = 0
	int named = 0
	int ok = 1
	int i = 0
	# The mode comes first, so that it decides how the rest is read.
	while (i < rest.length):
		if (strcmp(rest[i], c"--changed") == 0): o.mode = wbd_watch_changed
		else if (strcmp(rest[i], c"--check") == 0): o.mode = wbd_watch_check
		i = i + 1
	i = 0
	while (ok && (i < rest.length)):
		char* a = rest[i]
		if ((strcmp(a, c"--changed") == 0) || (strcmp(a, c"--check") == 0)): ok = 1
		else if (starts_with(a, c"--once-after=")): o.once_after = atoi(a + 13)
		else if (starts_with(a, c"--debounce-ms=")): o.debounce_ms = atoi(a + 14)
		else if ((strcmp(a, c"--debounce-ms") == 0) && (i + 1 < rest.length)):
			i = i + 1
			o.debounce_ms = atoi(rest[i])
		else if (o.mode == wbd_watch_check):
			# Everything else is bin/wv2 check's: an arch word, a flag, a FILE.
			if (ends_with(a, c".w") && (a[0] != '-')): o.files.push(a)
			else if ((a[0] == '-') || wbd_is_arch_word(a) || (strcmp(a, c"x86") == 0)): o.args.push(a)
			else: ok = 0
		else if (((strcmp(a, c"-f") == 0) || (strcmp(a, c"-j") == 0)) && (i + 1 < rest.length)):
			o.args.push(a)
			i = i + 1
			o.args.push(rest[i])
		else if ((strcmp(a, c"--keep-going") == 0) || (strcmp(a, c"--ordered-output") == 0)): o.args.push(a)
		else if (starts_with(a, c"-j") && (a[2] != 0)): o.args.push(a)
		else if ((strcmp(a, c"--no-cache") == 0) && (o.mode == wbd_watch_targets)): o.args.push(a)
		else if ((a[0] != '-') && (o.mode == wbd_watch_targets)):
			o.args.push(a)
			named = named + 1
		else: ok = 0
		i = i + 1
	if ((o.mode == wbd_watch_targets) && (named == 0)): ok = 0
	if ((o.mode == wbd_watch_check) && (o.files.length == 0)): ok = 0
	if ((o.debounce_ms < 0) || (o.once_after < 0)): ok = 0
	if (ok == 0):
		wbd_watch_usage()
		return 0
	return o


void wbd_watch_print_run(json_value* params):
	string_builder* s = string_new()
	string_append(s, c"wbuildd watch: run ")
	string_append_int(s, jfield_int(params, c"run", 0))
	json_value* saved = jfield_array(params, c"saved")
	int count = jfield_int(params, c"saved_count", 0)
	if ((saved != 0) && (count > 0)):
		string_append(s, c": saved ")
		for i in range(json_array_length(saved)):
			if (i > 0): string_append(s, c", ")
			string_append(s, wbd_json_text(json_array_get(saved, i)))
		if (count > json_array_length(saved)):
			string_append(s, c" (and ")
			string_append_int(s, count - json_array_length(saved))
			string_append(s, c" more)")
		string_append(s, c"; started after ")
		string_append_int(s, jfield_int(params, c"latency_ms", 0))
		string_append(s, c" ms")
	string_append_char(s, 10)
	wbd_err(s.data)
	string_free(s)


void wbd_append_count(string_builder* s, int n, char* noun):
	string_append_int(s, n)
	string_append_char(s, ' ')
	string_append(s, noun)
	if (n != 1): string_append_char(s, 's')


# The status line of one run: what ran, whether it passed, how long.
void wbd_watch_print_done(json_value* params):
	int status = jfield_int(params, c"status", 1)
	int total = jfield_int(params, c"total", -1)
	int completed = jfield_int(params, c"completed", 0)
	int cached = jfield_int(params, c"cached", 0)
	int aggregates = jfield_int(params, c"aggregates", 0)
	int selected = jfield_int(params, c"selected", -1)
	string_builder* s = string_new()
	string_append(s, c"wbuildd watch: run ")
	string_append_int(s, jfield_int(params, c"run", 0))
	if (status == 0): string_append(s, c": passed, ")
	else:
		string_append(s, c": failed (status ")
		string_append_int(s, status)
		string_append(s, c"), ")
	if (selected == 0): string_append(s, c"0 targets (nothing selected), ")
	else if (total >= 0):
		if ((status != 0) && (completed < total)):
			string_append_int(s, completed)
			string_append(s, c" of ")
		wbd_append_count(s, total, c"target")
		if ((status != 0) && (completed < total)): string_append(s, c" finished")
		# A step-less target (an umbrella) neither runs nor is cached.
		string_append(s, c" (")
		string_append_int(s, completed - cached - aggregates)
		string_append(s, c" ran, ")
		string_append_int(s, cached)
		string_append(s, c" cached")
		if (aggregates > 0):
			string_append(s, c", ")
			wbd_append_count(s, aggregates, c"aggregate")
		string_append(s, c"), ")
	string_append_int(s, jfield_int(params, c"elapsed_ms", 0))
	string_append(s, c" ms\n")
	write_all(1, s.data, s.length)
	string_free(s)


# One 'watch --check' batch: FILE's diagnostics exactly as 'bin/wv2 check
# --json FILE' prints them, then the terminator record.
void wbd_watch_print_check(json_value* params):
	char* out = wbd_json_text(json_object_get(params, c"stdout"))
	char* err = wbd_json_text(json_object_get(params, c"stderr"))
	write_all(2, err, strlen(err))
	json_value* done = json_object()
	json_object_set(done, c"watch", json_string(c"done"))
	json_object_set(done, c"file", json_string(wbd_json_text(json_object_get(params, c"file"))))
	json_object_set(done, c"run", json_int(jfield_int(params, c"run", 0)))
	json_object_set(done, c"status", json_int(jfield_int(params, c"status", -1)))
	json_object_set(done, c"errors", json_int(jfield_int(params, c"errors", 0)))
	json_object_set(done, c"warnings", json_int(jfield_int(params, c"warnings", 0)))
	json_object_set(done, c"cached", json_bool(jfield_flag(params, c"cached")))
	json_object_set(done, c"elapsed_ms", json_int(jfield_int(params, c"elapsed_ms", 0)))
	json_object_set(done, c"latency_ms", json_int(jfield_int(params, c"latency_ms", 0)))
	char* line = json_stringify(done)
	# One write for the batch, so a reader never sees half of it.
	string_builder* s = string_new()
	string_append(s, out)
	if ((s.length > 0) && (s.data[s.length - 1] != 10)): string_append_char(s, 10)
	string_append(s, line)
	string_append_char(s, 10)
	write_all(1, s.data, s.length)
	string_free(s)
	free(line)
	json_free(done)


int wbd_watch_exit_status():
	# Ctrl-C is how a watch ends: a clean exit. SIGTERM and SIGHUP keep
	# the usual 128+signal.
	if ((wbd_watch_signal == 0) || (wbd_watch_signal == sigint)): return 0
	return 128 + wbd_watch_signal


# One connection's worth of watching. Returns the exit status, or -1 when
# the daemon went away and the watch should connect again.
int wbd_watch_session(wbd_watch_options* o, int wake_fd):
	int fd = wbd_connect_client()
	if (fd < 0):
		wbd_err(c"wbuildd watch: no daemon is listening, and none could be started\n")
		return 2
	json_value* params = json_object()
	json_object_set(params, c"protocol", json_int(wbd_protocol))
	char* cwd = wbd_cwd()
	json_object_set(params, c"cwd", json_string(cwd))
	free(cwd)
	char* mode = c"targets"
	if (o.mode == wbd_watch_changed): mode = c"changed"
	if (o.mode == wbd_watch_check): mode = c"check"
	json_object_set(params, c"mode", json_string(mode))
	json_value* list_json = json_array()
	for char* a in o.args: json_array_push(list_json, json_string(a))
	json_object_set(params, c"args", list_json)
	json_value* files = json_array()
	for char* f in o.files: json_array_push(files, json_string(f))
	json_object_set(params, c"files", files)
	json_object_set(params, c"debounce_ms", json_int(o.debounce_ms))
	json_object_set(params, c"runs", json_int(wbd_watch_seen))
	json_value* env = json_array()
	char** envp = env_current()
	int e = 0
	while (e < env_vector_count(envp)):
		json_array_push(env, json_string(strv_get(envp, e)))
		e = e + 1
	json_object_set(params, c"env", env)
	int mask = wbd_umask(0)
	wbd_umask(mask)
	json_object_set(params, c"umask", json_int(mask))
	json_value* request = jsonrpc_request_new(1, c"watch", params)
	char* body = json_stringify(request)
	json_free(request)
	string_builder* frame = string_new()
	string_append(frame, c"Content-Length: ")
	string_append_int(frame, strlen(body))
	string_append(frame, c"\r\n\r\n")
	string_append(frame, body)
	free(body)
	int* stdio = cast(int*, malloc(3 * __word_size__))
	stdio[0] = 0
	stdio[1] = 1
	stdio[2] = 2
	int sent = unix_send_fds(fd, frame.data, frame.length, stdio, 3)
	if ((sent > 0) && (sent < frame.length)):
		if (write_all(fd, frame.data + sent, frame.length - sent) < 0): sent = -1
	free(cast(char*, stdio))
	string_free(frame)
	if (sent <= 0):
		close(fd)
		wbd_err(c"wbuildd watch: could not send the watch request\n")
		return 2
	frame_reader* reader = frame_reader_new(fd)
	char* fds = cast(char*, malloc(2 * 8))
	char* scratch = cast(char*, malloc(64))
	int result = -1
	int stopping = 0
	int stop_by_ms = 0
	int alive = 1
	while (alive):
		# A stop request ends the watch at once, unless a run is in
		# flight: that run was sent the signal (wbd_watch_on_signal), and
		# the client leaves when it has reported, so its last output is
		# not cut off -- or after three seconds, or at a second signal.
		if (wbd_watch_signal != 0):
			if (stopping == 0):
				stopping = 1
				stop_by_ms = time_monotonic_ms() + 3000
			if ((wbd_watch_run_pid <= 0) || (wbd_watch_signals > 1) || (stop_by_ms - time_monotonic_ms() <= 0)):
				result = wbd_watch_exit_status()
				break
		int length = 0
		char* text = frame_take_buffered_message(reader, &length)
		if (text == 0):
			if (reader.error): break
			process_pollfd_set(fds, 0, fd, 1)
			process_pollfd_set(fds, 1, wake_fd, 1)
			int wait_ms = -1
			if (stopping): wait_ms = stop_by_ms - time_monotonic_ms()
			if (stopping && (wait_ms < 0)): wait_ms = 0
			int ready = poll(cast(int*, fds), 2, wait_ms)
			if (ready <= 0): continue
			if (process_pollfd_revents(fds, 1) != 0): read(wake_fd, scratch, 64)
			if (process_pollfd_revents(fds, 0) != 0):
				int count = frame_reader_fill(reader)
				if ((count <= 0) && (count != -4) && (count != -11)): alive = 0
			continue
		json_value* message = json_parse(text)
		free(text)
		if ((message == 0) || (message.type != json_type_object())): break
		char* method = jfield_string(message, c"method")
		json_value* note = json_object_get(message, c"params")
		if (method == 0):
			# An answer to the request itself: the daemon refused it (or
			# is too old to know 'watch').
			char* why = c"the daemon does not know 'watch' (restart it: bin/wbuildd stop)"
			json_value* refused = json_object_get(message, c"result")
			if ((refused != 0) && (refused.type == json_type_object())):
				if (jfield_string(refused, c"error") != 0): why = jfield_string(refused, c"error")
			wbd_err2(c"wbuildd watch: ", why)
			result = 2
			break
		if ((note == 0) || (note.type != json_type_object())): break
		if (strcmp(method, c"watch_started") == 0):
			wbd_err(c"wbuildd watch: watching (Ctrl-C to stop)\n")
		else if (strcmp(method, c"watch_run") == 0):
			wbd_watch_run_pid = jfield_int(note, c"pid", 0)
			# A signal that arrived before the pid was known.
			if ((wbd_watch_signal != 0) && (wbd_watch_run_pid > 0)): kill(wbd_watch_run_pid, wbd_watch_signal)
			wbd_watch_print_run(note)
		else if ((strcmp(method, c"watch_done") == 0) || (strcmp(method, c"watch_check") == 0)):
			if (strcmp(method, c"watch_done") == 0):
				wbd_watch_run_pid = 0
				wbd_watch_print_done(note)
			else: wbd_watch_print_check(note)
			wbd_watch_seen = wbd_watch_seen + 1
			if (stopping || ((o.once_after > 0) && (wbd_watch_seen >= o.once_after))):
				result = wbd_watch_exit_status()
				break
		else if (strcmp(method, c"watch_end") == 0):
			char* reason = jfield_string(note, c"reason")
			if (reason == 0): reason = c"the daemon ended the watch"
			if (jfield_flag(note, c"restart")):
				wbd_err2(c"wbuildd watch: ", strjoin(reason, c"; connecting again"))
				break
			wbd_err2(c"wbuildd watch: ", reason)
			result = 1
			break
		json_free(message)
	wbd_watch_run_pid = 0
	frame_reader_free(reader)
	close(fd)
	free(fds)
	free(scratch)
	if ((result < 0) && (wbd_watch_signal != 0)): result = wbd_watch_exit_status()
	return result


int wbd_watch_main(list[char*] rest):
	wbd_watch_options* o = wbd_watch_parse(rest)
	if (o == 0): return 2
	# The daemon is Linux-only (inotify, AF_UNIX descriptor passing); the
	# inotify shim fails without entering the kernel everywhere else.
	int probe = inotify_init()
	if (probe < 0):
		wbd_err(c"wbuildd watch: not supported on this host: it needs the wbuildd daemon, which needs Linux inotify\n")
		return 2
	close(probe)
	if (wbd_no_daemon):
		wbd_err(c"wbuildd watch: needs the daemon (--no-daemon or WBUILDD=0 is set)\n")
		return 2
	for k in range(3):
		# F_GETFD: all three standard descriptors must exist to be passed.
		if (sys_fcntl(k, 1, 0) < 0):
			wbd_err(c"wbuildd watch: a standard descriptor is closed\n")
			return 2
	int wake_read = 0
	int wake_write = 0
	if (process_make_pipe(&wake_read, &wake_write) != 0):
		wbd_err(c"wbuildd watch: cannot create a pipe\n")
		return 2
	wbd_watch_wake_fd = wake_write
	wexec_install_termination_handler(cast(int, wbd_watch_on_signal))
	# The daemon exits when its own binary (or bin/wexec) is rebuilt, which
	# a watched run can do itself: connect again, to the daemon the next
	# client starts. Give up when it keeps going away without a run.
	int empty_sessions = 0
	while (1):
		int seen = wbd_watch_seen
		int result = wbd_watch_session(o, wake_read)
		if (result >= 0): return result
		if (wbd_watch_seen == seen): empty_sessions = empty_sessions + 1
		else: empty_sessions = 0
		if (empty_sessions >= 3):
			wbd_err(c"wbuildd watch: lost the daemon\n")
			return 1
		process_sleep_ms(200)
	return 0


void wbd_usage():
	wbd_err(c"usage: wbuildd [--socket PATH] [--no-daemon|--require-daemon] [--no-autostart] <command> [args...]\n")
	wbd_err(c"  serve|start [--prewarm-manifest M | --no-prewarm] [--no-refresh] [--log FILE] [--idle-timeout-ms N]\n")
	wbd_err(c"  stop | status [--json]                                           control it\n")
	wbd_err(c"  check|deps|symbols|defhash ARGS  == bin/wv2 <command> ARGS\n")
	wbd_err(c"  changed ARGS              == bin/wtest changed ARGS\n")
	wbd_err(c"  build ARGS                == bin/wexec ARGS\n")
	wbd_err(c"  watch [--changed | --check] ARGS   rerun targets, or re-check files, on each save\n")
	wbd_err(c"  affected PATH...          memoized requests an edit to PATH re-checks\n")


int main(int argc, int argv):
	wbd_socket_path = c"bin/.wbuildd.sock"
	wbd_argv0 = wbd_arg(argv, 0)
	char* env_switch = env_get(c"WBUILDD")
	if ((env_switch != 0) && (strcmp(env_switch, c"0") == 0)): wbd_no_daemon = 1
	int i = 1
	while ((i < argc) && (wbd_arg(argv, i)[0] == '-')):
		char* flag = wbd_arg(argv, i)
		if ((strcmp(flag, c"--socket") == 0) && (i + 1 < argc)):
			i = i + 1
			wbd_socket_path = wbd_arg(argv, i)
		else if (strcmp(flag, c"--no-daemon") == 0): wbd_no_daemon = 1
		else if (strcmp(flag, c"--require-daemon") == 0): wbd_require_daemon = 1
		else if (strcmp(flag, c"--no-autostart") == 0): wbd_no_autostart = 1
		else:
			wbd_usage()
			return 2
		i = i + 1
	if (i >= argc):
		wbd_usage()
		return 2
	char* command = wbd_arg(argv, i)
	list[char*] rest = new list[char*]
	i = i + 1
	while (i < argc):
		rest.push(wbd_arg(argv, i))
		i = i + 1
	if (strcmp(command, c"check") == 0): return wbd_query(c"check", c"bin/wv2", c"check", rest)
	if (strcmp(command, c"deps") == 0): return wbd_query(c"deps", c"bin/wv2", c"deps", rest)
	if (strcmp(command, c"symbols") == 0):
		return wbd_query(c"symbols", c"bin/wv2", c"symbols", rest)
	if (strcmp(command, c"defhash") == 0):
		return wbd_query(c"defhash", c"bin/wv2", c"defhash", rest)
	if (strcmp(command, c"changed") == 0):
		return wbd_query(c"test_changed", c"bin/wtest", c"changed", rest)
	if (strcmp(command, c"build") == 0): return wbd_build_main(rest)
	if (strcmp(command, c"watch") == 0): return wbd_watch_main(rest)
	if (strcmp(command, c"affected") == 0): return wbd_affected_main(rest)
	if (strcmp(command, c"status") == 0): return wbd_status_main(rest)
	if (strcmp(command, c"stop") == 0): return wbd_stop_main()
	if ((strcmp(command, c"serve") == 0) || (strcmp(command, c"start") == 0)):
		wbd_serve_options* o = new wbd_serve_options()
		o.prewarm = 1
		o.refresh = 1
		o.prewarm_manifest = 0
		o.log_path = 0
		o.detach = 0
		o.idle_timeout_ms = 0
		int j = 0
		while (j < rest.length):
			char* opt = rest[j]
			if ((strcmp(opt, c"--prewarm-manifest") == 0) && (j + 1 < rest.length)):
				j = j + 1
				o.prewarm_manifest = rest[j]
			else if (strcmp(opt, c"--no-prewarm") == 0): o.prewarm = 0
			else if (strcmp(opt, c"--no-refresh") == 0): o.refresh = 0
			else if ((strcmp(opt, c"--log") == 0) && (j + 1 < rest.length)):
				j = j + 1
				o.log_path = rest[j]
			else if ((strcmp(opt, c"--idle-timeout-ms") == 0) && (j + 1 < rest.length)):
				j = j + 1
				o.idle_timeout_ms = atoi(rest[j])
			else if (strcmp(opt, c"--detach") == 0): o.detach = 1
			else:
				wbd_usage()
				return 2
			j = j + 1
		if (strcmp(command, c"serve") == 0): return wbd_serve(o)
		if (o.log_path == 0): o.log_path = c"bin/.wbuildd.log"
		return wbd_start_main(wbd_arg(argv, 0), o)
	wbd_usage()
	return 2
