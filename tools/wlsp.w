# wbuild: binary=wlsp staged
/*
wlsp: an in-tree Language Server Protocol server for W (issue #484).

Decision (docs/projects/wlsp.md): wlsp is a thin adapter. It owns no
analysis of its own -- it translates LSP requests into the compiler's
existing `check --json` and `symbols --json` answers and translates the
replies back into LSP. It gets those answers from a running wbuildd when
one is listening (warm, ~ms) and from the one-shot compiler otherwise,
by invoking bin/wbuildd exactly as every other wbuildd client does:
bin/wbuildd check/symbols connects to the daemon and transparently falls
back to running bin/wv2 itself (the §2.6 invariant). When bin/wbuildd is
not built at all, wlsp runs bin/wv2 directly, so it always has a path to
an answer.

  wlsp [--backend bin/wbuildd|bin/wv2]

speaks LSP over stdin/stdout using lib/framing.w Content-Length frames
and lib/json_rpc.w (jsonrpc_serve_blocking). Methods, first slice:

  initialize / initialized / shutdown / exit        lifecycle
  textDocument/didOpen / didChange / didClose       document sync (full)
  textDocument/publishDiagnostics                   from `check --json`
  textDocument/hover                                 from `symbols --json`
                                                     (kind, name, type and the
                                                     function's contract clauses)
  textDocument/definition                            from `symbols --json`

didChange is full-text sync (TextDocumentSyncKind.Full == 1): each change
carries the whole document, which wlsp keeps in memory. To analyze the
possibly-unsaved buffer, wlsp writes it to a stable per-document scratch
file under bin/ (one path per open document, reused across edits so a
warm daemon can memoize it) and runs check/symbols on that path. Module
imports (`import lib.x`) resolve from the working directory, not the
file's directory, so the scratch location does not change resolution.

Hover and definition are backed by `symbols --json`, which dumps the
global symbol table (name, kind, type, declaration file/line/column) for
the whole import closure. wlsp finds the identifier under the cursor in
the buffer and looks it up by name. That covers go-to-definition and a
type/kind hover for any declared global (functions, globals, structs,
unions, enums, aliases). Deferred (see the design doc): locals and
parameters, scope-aware resolution, completion, references,
signatureHelp, rename, incremental sync, and multi-file diagnostic
fan-out -- none of which `symbols --json` exposes today.
*/
import lib.lib
import lib.json_rpc
import lib.framing
import lib.process
import lib.path
import lib.file
import structures.string
import structures.json


const int lsp_backend_timeout_ms = 120000


/* ---- state ---- */

int lsp_out_fd
int lsp_shutdown_received
char* lsp_backend_tool            # bin/wbuildd or bin/wv2 (chosen at start)
char* lsp_cwd
map[char*, char*] lsp_docs        # uri -> current buffer text
map[char*, char*] lsp_temps       # uri -> repo-relative scratch path
int lsp_temp_seq
char* lsp_resolve_uri             # borrowed URI from the latest lsp_resolve


/* ---- forward declarations (single-pass) ---- */

int hex_digit_value(int c);
int lsp_is_ident(int c);
char* lsp_argv(int argv, int i);


/* ---- small helpers ---- */

char* lsp_cwd_get():
	char* buf = cast(char*, malloc(4096))
	int n = getcwd(buf, 4096)
	if (n < 0): buf[0] = 0
	return buf


# Borrowed string member of a JSON object, or 0.
char* lsp_str(json_value* object, char* key):
	if ((object == 0) || (object.type != json_type_object())): return 0
	json_value* v = json_object_get(object, key)
	if ((v == 0) || (v.type != json_type_string())): return 0
	return v.string_value


int lsp_int(json_value* object, char* key, int fallback):
	if ((object == 0) || (object.type != json_type_object())): return fallback
	json_value* v = json_object_get(object, key)
	if ((v == 0) || (v.type != json_type_int())): return fallback
	return v.int_value


json_value* lsp_obj(json_value* object, char* key):
	if ((object == 0) || (object.type != json_type_object())): return 0
	return json_object_get(object, key)


# Minimal percent-decode of a file:// URI into a filesystem path. ASCII
# paths (the common and tested case) pass through unchanged apart from
# %XX escapes; a stray '%' is kept verbatim.
char* lsp_uri_to_path(char* uri):
	char* p = uri
	if (starts_with(uri, c"file://")): p = uri + 7
	string_builder* s = string_new()
	int i = 0
	while (p[i] != 0):
		if ((p[i] == '%') && (p[i + 1] != 0) && (p[i + 2] != 0)):
			int hi = hex_digit_value(p[i + 1])
			int lo = hex_digit_value(p[i + 2])
			if ((hi >= 0) && (lo >= 0)):
				string_append_char(s, hi * 16 + lo)
				i = i + 3
				continue
		string_append_char(s, p[i])
		i = i + 1
	char* out = s.data
	free(s)
	return out


int hex_digit_value(int c):
	if ((c >= '0') && (c <= '9')): return c - '0'
	if ((c >= 'a') && (c <= 'f')): return c - 'a' + 10
	if ((c >= 'A') && (c <= 'F')): return c - 'A' + 10
	return 0 - 1


# file:// URI for an absolute filesystem path (ASCII paths only; good
# enough for the compiler's own output, which is plain repo paths).
char* lsp_path_to_uri(char* path):
	return strjoin(c"file://", path)


# The absolute path the compiler prints for a repo-relative scratch path.
char* lsp_abs(char* rel):
	string_builder* s = string_new()
	string_append(s, lsp_cwd)
	string_append_char(s, '/')
	string_append(s, rel)
	char* out = s.data
	free(s)
	return out


/* ---- document store ---- */

char* lsp_temp_for(char* uri):
	if (uri in lsp_temps): return lsp_temps[uri]
	string_builder* s = string_new()
	string_append(s, c"bin/wlsp_")
	string_append_int(s, getpid())
	string_append_char(s, '_')
	string_append_int(s, lsp_temp_seq)
	string_append(s, c".w")
	lsp_temp_seq = lsp_temp_seq + 1
	char* rel = s.data
	free(s)
	lsp_temps[strclone(uri)] = rel
	return rel


void lsp_doc_set(char* uri, char* text):
	if (uri in lsp_docs):
		free(lsp_docs[uri])
		lsp_docs[uri] = strclone(text)
	else:
		lsp_docs[strclone(uri)] = strclone(text)


void lsp_doc_remove(char* uri):
	if ((uri in lsp_docs) == 0): return
	free(lsp_docs[uri])
	lsp_docs.remove(uri)
	if (uri in lsp_temps): unlink(lsp_temps[uri])


# Writes the current buffer to the document's scratch file; returns its
# repo-relative path, or 0 when the write fails.
char* lsp_write_scratch(char* uri):
	char* text = lsp_docs.get(uri, 0)
	if (text == 0): return 0
	char* rel = lsp_temp_for(uri)
	if (file_write_text(rel, text) == 0): return 0
	return rel


/* ---- compiler backend (wbuildd client, with one-shot fallback) ---- */

# Runs 'bin/wbuildd <cmd> --json --quiet <rel>' (which talks to the
# daemon when one is up and otherwise runs the one-shot compiler itself),
# or 'bin/wv2 <cmd> ...' when wbuildd is not built. Captures stdout.
process_result* lsp_backend(char* cmd, char* rel):
	char** argv = strv_new(5)
	strv_set(argv, 0, lsp_backend_tool)
	strv_set(argv, 1, cmd)
	strv_set(argv, 2, c"--json")
	strv_set(argv, 3, c"--quiet")
	strv_set(argv, 4, rel)
	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_null
	opts.stdout_mode = process_pipe
	opts.stderr_mode = process_pipe
	process_result* result = process_run(lsp_backend_tool, argv, opts, 0, lsp_backend_timeout_ms)
	free(cast(char*, opts))
	free(cast(char*, argv))
	return result


# Does a diagnostic/symbol 'file' field name the document's scratch file?
int lsp_is_doc_file(char* file, char* rel, char* abs):
	if (file == 0): return 0
	if (strcmp(file, abs) == 0): return 1
	return ends_with(file, rel)


/* ---- diagnostics (textDocument/publishDiagnostics) ---- */

int lsp_severity_code(char* severity):
	if (severity == 0): return 1
	if (strcmp(severity, c"error") == 0): return 1
	if (strcmp(severity, c"warning") == 0): return 2
	if (strcmp(severity, c"information") == 0): return 3
	return 3


json_value* lsp_position(int line, int character):
	json_value* p = json_object()
	int l = line
	if (l < 0): l = 0
	int c = character
	if (c < 0): c = 0
	json_object_set(p, c"line", json_int(l))
	json_object_set(p, c"character", json_int(c))
	return p


json_value* lsp_range(int line, int col, int end_line, int end_col):
	json_value* r = json_object()
	json_object_set(r, c"start", lsp_position(line, col))
	json_object_set(r, c"end", lsp_position(end_line, end_col))
	return r


# Builds the diagnostics array for one check --json output, keeping only
# records that belong to the document's scratch file. Positions convert
# from the compiler's 1-based line/column to LSP's 0-based.
json_value* lsp_diagnostics_from(char* ndjson, char* rel, char* abs):
	json_value* diags = json_array()
	string_builder* line = string_new()
	int i = 0
	while (1):
		int c = ndjson[i]
		if ((c == 10) || (c == 0)):
			if (line.length > 0):
				json_value* rec = json_parse(line.data)
				if ((rec != 0) && (rec.type == json_type_object())):
					char* file = lsp_str(rec, c"file")
					if (lsp_is_doc_file(file, rel, abs)):
						int l0 = lsp_int(rec, c"line", 1) - 1
						int c0 = lsp_int(rec, c"column", 1) - 1
						int el = lsp_int(rec, c"end_line", lsp_int(rec, c"line", 1)) - 1
						int ec = lsp_int(rec, c"end_column", lsp_int(rec, c"column", 1)) - 1
						json_value* diag = json_object()
						json_object_set(diag, c"range", lsp_range(l0, c0, el, ec))
						json_object_set(diag, c"severity", json_int(lsp_severity_code(lsp_str(rec, c"severity"))))
						char* code = lsp_str(rec, c"code")
						if (code != 0): json_object_set(diag, c"code", json_string(code))
						json_object_set(diag, c"source", json_string(c"w"))
						char* msg = lsp_str(rec, c"message")
						if (msg == 0): msg = c""
						json_object_set(diag, c"message", json_string(msg))
						json_array_push(diags, diag)
				if (rec != 0): json_free(rec)
			string_clear(line)
			if (c == 0): break
		else: string_append_char(line, c)
		i = i + 1
	string_free(line)
	return diags


void lsp_publish_diagnostics(char* uri, json_value* diags):
	json_value* params = json_object()
	json_object_set(params, c"uri", json_string(uri))
	json_object_set(params, c"diagnostics", diags)
	# jsonrpc_write_notification takes ownership of params (and diags).
	jsonrpc_write_notification(lsp_out_fd, c"textDocument/publishDiagnostics", params)


void lsp_analyze(char* uri):
	if ((uri in lsp_docs) == 0): return
	char* rel = lsp_write_scratch(uri)
	if (rel == 0):
		lsp_publish_diagnostics(uri, json_array())
		return
	char* abs = lsp_abs(rel)
	process_result* result = lsp_backend(c"check", rel)
	json_value* diags = json_array()
	if (result != 0):
		json_free(diags)
		diags = lsp_diagnostics_from(result.stdout_text, rel, abs)
		process_result_free(result)
	free(abs)
	lsp_publish_diagnostics(uri, diags)


/* ---- symbol lookup (hover / definition), backed by symbols --json ---- */

# The identifier covering the (0-based) line/character position in text,
# or 0 when the cursor is not on a word character. Columns are counted in
# bytes; UTF-16 offsets are deferred (ASCII identifiers only).
char* lsp_word_at(char* text, int line, int character):
	int i = 0
	int cur_line = 0
	while ((text[i] != 0) && (cur_line < line)):
		if (text[i] == 10): cur_line = cur_line + 1
		i = i + 1
	# i is at the start of the target line.
	int line_start = i
	int col = 0
	while ((text[i] != 0) && (text[i] != 10) && (col < character)):
		i = i + 1
		col = col + 1
	# Expand left and right over identifier characters.
	int start = i
	while (start > line_start):
		if (lsp_is_ident(text[start - 1]) == 0): break
		start = start - 1
	int end = i
	while ((text[end] != 0) && (text[end] != 10) && lsp_is_ident(text[end])):
		end = end + 1
	if (end <= start): return 0
	int n = end - start
	char* word = cast(char*, malloc(n + 1))
	int k = 0
	while (k < n):
		word[k] = text[start + k]
		k = k + 1
	word[n] = 0
	return word


int lsp_is_ident(int c):
	if ((c >= 'a') && (c <= 'z')): return 1
	if ((c >= 'A') && (c <= 'Z')): return 1
	if ((c >= '0') && (c <= '9')): return 1
	if (c == '_'): return 1
	return 0


# The first symbols --json record whose "name" equals name, as an owned
# clone, or 0. A local declaration (in the document's own scratch file)
# wins over an imported one of the same name.
json_value* lsp_find_symbol(char* uri, char* name, char* rel, char* abs):
	process_result* result = lsp_backend(c"symbols", rel)
	if (result == 0): return 0
	json_value* best = 0
	int best_local = 0
	char* ndjson = result.stdout_text
	string_builder* line = string_new()
	int i = 0
	while (1):
		int c = ndjson[i]
		if ((c == 10) || (c == 0)):
			if (line.length > 0):
				json_value* rec = json_parse(line.data)
				if ((rec != 0) && (rec.type == json_type_object())):
					char* rname = lsp_str(rec, c"name")
					if ((rname != 0) && (strcmp(rname, name) == 0)):
						int local = lsp_is_doc_file(lsp_str(rec, c"file"), rel, abs)
						if ((best == 0) || (local && (best_local == 0))):
							if (best != 0): json_free(best)
							best = rec
							best_local = local
							rec = 0
				if (rec != 0): json_free(rec)
			string_clear(line)
			if (c == 0): break
		else: string_append_char(line, c)
		i = i + 1
	string_free(line)
	process_result_free(result)
	return best


/* ---- request handlers ---- */

json_value* lsp_initialize(json_value* params, void* ctx):
	json_value* sync = json_object()
	json_object_set(sync, c"openClose", json_bool(1))
	json_object_set(sync, c"change", json_int(1))     # TextDocumentSyncKind.Full
	json_value* caps = json_object()
	json_object_set(caps, c"textDocumentSync", sync)
	json_object_set(caps, c"hoverProvider", json_bool(1))
	json_object_set(caps, c"definitionProvider", json_bool(1))
	json_value* info = json_object()
	json_object_set(info, c"name", json_string(c"wlsp"))
	json_value* result = json_object()
	json_object_set(result, c"capabilities", caps)
	json_object_set(result, c"serverInfo", info)
	return result


json_value* lsp_initialized(json_value* params, void* ctx):
	return 0


json_value* lsp_do_shutdown(json_value* params, void* ctx):
	lsp_shutdown_received = 1
	return json_null()


json_value* lsp_exit(json_value* params, void* ctx):
	int code = 1
	if (lsp_shutdown_received): code = 0
	exit(code)
	return 0


json_value* lsp_did_open(json_value* params, void* ctx):
	json_value* doc = lsp_obj(params, c"textDocument")
	char* uri = lsp_str(doc, c"uri")
	char* text = lsp_str(doc, c"text")
	if ((uri == 0) || (text == 0)): return 0
	lsp_doc_set(uri, text)
	lsp_analyze(uri)
	return 0


json_value* lsp_did_change(json_value* params, void* ctx):
	json_value* doc = lsp_obj(params, c"textDocument")
	char* uri = lsp_str(doc, c"uri")
	if (uri == 0): return 0
	json_value* changes = lsp_obj(params, c"contentChanges")
	if ((changes == 0) || (changes.type != json_type_array())): return 0
	int n = json_array_length(changes)
	if (n == 0): return 0
	# Full sync: the last change carries the whole document.
	json_value* last = json_array_get(changes, n - 1)
	char* text = lsp_str(last, c"text")
	if (text == 0): return 0
	lsp_doc_set(uri, text)
	lsp_analyze(uri)
	return 0


json_value* lsp_did_close(json_value* params, void* ctx):
	json_value* doc = lsp_obj(params, c"textDocument")
	char* uri = lsp_str(doc, c"uri")
	if (uri == 0): return 0
	lsp_doc_remove(uri)
	lsp_publish_diagnostics(uri, json_array())
	return 0


# Resolves the identifier under the cursor and its symbol record. Stores
# the owned record in *rec_out (0 when not found) and returns its
# repo-relative scratch path and abs path for the caller to free, or 0.
char* lsp_resolve(json_value* params, json_value** rec_out, char** abs_out):
	*rec_out = 0
	*abs_out = 0
	json_value* doc = lsp_obj(params, c"textDocument")
	char* uri = lsp_str(doc, c"uri")
	if (uri == 0): return 0
	char* text = lsp_docs.get(uri, 0)
	if (text == 0): return 0
	json_value* pos = lsp_obj(params, c"position")
	int line = lsp_int(pos, c"line", 0)
	int character = lsp_int(pos, c"character", 0)
	char* word = lsp_word_at(text, line, character)
	if (word == 0): return 0
	char* rel = lsp_write_scratch(uri)
	if (rel == 0):
		free(word)
		return 0
	char* abs = lsp_abs(rel)
	json_value* rec = lsp_find_symbol(uri, word, rel, abs)
	free(word)
	*rec_out = rec
	*abs_out = abs
	# uri is borrowed from the map; stash it for definition's remap.
	lsp_resolve_uri = uri
	return rel


# Append the "requires" or "ensures" array of a symbols --json record,
# when it has one, as indented clause lines.
void lsp_hover_clauses(string_builder* v, json_value* rec, char* word):
	json_value* clauses = json_object_get(rec, word)
	if ((clauses == 0) || (clauses.type != json_type_array())): return
	for i in range(json_array_length(clauses)):
		json_value* clause = json_array_get(clauses, i)
		if ((clause == 0) || (clause.type != json_type_string())): continue
		string_append(v, c"\x0a\x09")
		string_append(v, word)
		string_append_char(v, ' ')
		string_append(v, clause.string_value)


json_value* lsp_hover(json_value* params, void* ctx):
	json_value* rec = 0
	char* abs = 0
	char* rel = lsp_resolve(params, &rec, &abs)
	if (abs != 0): free(abs)
	if ((rel == 0) || (rec == 0)): return json_null()
	char* kind = lsp_str(rec, c"kind")
	char* name = lsp_str(rec, c"name")
	char* type = lsp_str(rec, c"type")
	if (kind == 0): kind = c"symbol"
	if (name == 0): name = c""
	if (type == 0): type = c""
	string_builder* v = string_new()
	string_append(v, c"```w\x0a")
	string_append(v, kind)
	string_append_char(v, ' ')
	string_append(v, name)
	string_append(v, c": ")
	string_append(v, type)
	# A function's contract (docs/projects/contracts.md), one clause per
	# line under the signature as it is written in the source
	lsp_hover_clauses(v, rec, c"requires")
	lsp_hover_clauses(v, rec, c"ensures")
	string_append(v, c"\x0a```")
	json_value* contents = json_object()
	json_object_set(contents, c"kind", json_string(c"markdown"))
	json_object_set(contents, c"value", json_string(v.data))
	string_free(v)
	json_value* result = json_object()
	json_object_set(result, c"contents", contents)
	json_free(rec)
	return result


json_value* lsp_definition(json_value* params, void* ctx):
	json_value* rec = 0
	char* abs = 0
	char* rel = lsp_resolve(params, &rec, &abs)
	if ((rel == 0) || (rec == 0)):
		if (abs != 0): free(abs)
		if (rec != 0): json_free(rec)
		return json_null()
	char* file = lsp_str(rec, c"file")
	char* name = lsp_str(rec, c"name")
	int line = lsp_int(rec, c"line", 1) - 1
	int col = lsp_int(rec, c"column", 1) - 1
	int name_len = 0
	if (name != 0): name_len = strlen(name)
	# A definition in the document's own scratch file maps back to the
	# document URI; anything else keeps its real file:// URI.
	char* def_uri = 0
	if (lsp_is_doc_file(file, rel, abs)): def_uri = strclone(lsp_resolve_uri)
	else if (file != 0): def_uri = lsp_path_to_uri(file)
	else: def_uri = strclone(lsp_resolve_uri)
	free(abs)
	json_value* result = json_object()
	json_object_set(result, c"uri", json_string(def_uri))
	json_object_set(result, c"range", lsp_range(line, col, line, col + name_len))
	free(def_uri)
	json_free(rec)
	return result


/* ---- entry point ---- */

void lsp_choose_backend(int argc, int argv):
	lsp_backend_tool = 0
	int i = 1
	while (i < argc):
		char* a = lsp_argv(argv, i)
		if ((strcmp(a, c"--backend") == 0) && (i + 1 < argc)):
			lsp_backend_tool = lsp_argv(argv, i + 1)
			i = i + 1
		i = i + 1
	if (lsp_backend_tool == 0):
		if (path_exists(c"bin/wbuildd")): lsp_backend_tool = c"bin/wbuildd"
		else: lsp_backend_tool = c"bin/wv2"


char* lsp_argv(int argv, int i):
	char** slot = cast(char**, argv + i * __word_size__)
	return *slot


int main(int argc, int argv):
	lsp_out_fd = 1
	lsp_shutdown_received = 0
	lsp_temp_seq = 0
	lsp_cwd = lsp_cwd_get()
	lsp_docs = new map[char*, char*]
	lsp_temps = new map[char*, char*]
	lsp_choose_backend(argc, argv)

	jsonrpc_server* s = jsonrpc_server_new()
	s.context = cast(void*, s)
	jsonrpc_register(s, c"initialize", lsp_initialize)
	jsonrpc_register(s, c"initialized", lsp_initialized)
	jsonrpc_register(s, c"shutdown", lsp_do_shutdown)
	jsonrpc_register(s, c"exit", lsp_exit)
	jsonrpc_register(s, c"textDocument/didOpen", lsp_did_open)
	jsonrpc_register(s, c"textDocument/didChange", lsp_did_change)
	jsonrpc_register(s, c"textDocument/didClose", lsp_did_close)
	jsonrpc_register(s, c"textDocument/hover", lsp_hover)
	jsonrpc_register(s, c"textDocument/definition", lsp_definition)
	int status = jsonrpc_serve_blocking(s, 0, lsp_out_fd)
	jsonrpc_server_free(s)
	return 0 - status
