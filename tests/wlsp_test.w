/*
tools/wlsp.w end-to-end: drives the LSP server over a pipe with framed
JSON-RPC and checks the first-slice methods.

  - initialize advertises hover and definition and full-sync.
  - didOpen a clean document publishes an empty diagnostics list.
  - didOpen a document with an unknown symbol publishes one error
    diagnostic for that symbol, with a 0-based range.
  - hover over a declared function returns its kind and type, and its
    contract clauses.
  - definition over a use of that function points back at the document's
    own declaration line.
  - shutdown answers null and exit terminates the server.

The server is spawned with WBUILDD_AUTOSTART=0, so it exercises the
one-shot fallback (bin/wbuildd connects, finds no daemon, and runs the
compiler itself) with no daemon left behind. The warm-daemon path is the
same bin/wbuildd client and is covered by tests/wbuildd_test.w.
*/
# wbuild: x64
# wbuild: tool=tools/wlsp.w
# wbuild: tool=tools/wbuildd.w
# wbuild: timeout=180000
import lib.testing
import lib.process
import lib.framing
import lib.env
import structures.string
import structures.json


char* wlt_clean = c"import lib.lib\x0a\x0aint helper(int x):\x0a\x09requires x >= 0\x0a\x09ensures result > x\x0a\x09return x + 1\x0a\x0aint main():\x0a\x09return helper(2)\x0a"
char* wlt_bad = c"import lib.lib\x0a\x0aint main():\x0a\x09return nope_sym\x0a"


void wlt_send(int fd, json_value* msg):
	char* text = json_stringify(msg)
	frame_write_cstr(fd, text)
	free(text)
	json_free(msg)


json_value* wlt_recv(frame_reader* r):
	int length = 0
	char* body = frame_read_message(r, &length)
	if (body == 0): return 0
	json_value* v = json_parse(body)
	free(body)
	return v


json_value* wlt_request(int id, char* method, json_value* params):
	json_value* m = json_object()
	json_object_set(m, c"jsonrpc", json_string(c"2.0"))
	json_object_set(m, c"id", json_int(id))
	json_object_set(m, c"method", json_string(method))
	json_object_set(m, c"params", params)
	return m


json_value* wlt_notify(char* method, json_value* params):
	json_value* m = json_object()
	json_object_set(m, c"jsonrpc", json_string(c"2.0"))
	json_object_set(m, c"method", json_string(method))
	json_object_set(m, c"params", params)
	return m


json_value* wlt_text_document(char* uri, char* text):
	json_value* doc = json_object()
	json_object_set(doc, c"uri", json_string(uri))
	if (text != 0): json_object_set(doc, c"text", json_string(text))
	return doc


json_value* wlt_did_open_params(char* uri, char* text):
	json_value* p = json_object()
	json_object_set(p, c"textDocument", wlt_text_document(uri, text))
	return p


json_value* wlt_position_params(char* uri, int line, int character):
	json_value* p = json_object()
	json_object_set(p, c"textDocument", wlt_text_document(uri, 0))
	json_value* pos = json_object()
	json_object_set(pos, c"line", json_int(line))
	json_object_set(pos, c"character", json_int(character))
	json_object_set(p, c"position", pos)
	return p


# Borrowed object/array member.
json_value* wlt_get(json_value* object, char* key):
	if ((object == 0) || (object.type != json_type_object())): return 0
	return json_object_get(object, key)


char* wlt_str(json_value* object, char* key):
	json_value* v = wlt_get(object, key)
	if ((v == 0) || (v.type != json_type_string())): return 0
	return v.string_value


int wlt_num(json_value* object, char* key):
	json_value* v = wlt_get(object, key)
	if ((v == 0) || (v.type != json_type_int())): return 0 - 1
	return v.int_value


void test_wlsp():
	char* clean_uri = c"file:///wlsp_test/clean.w"
	char* bad_uri = c"file:///wlsp_test/bad.w"

	char** child_env = env_copy_with(env_current(), c"WBUILDD_AUTOSTART", c"0")
	char** argv = strv_new(1)
	strv_set(argv, 0, c"bin/wlsp")
	spawn_options* opts = spawn_options_new()
	opts.env = child_env
	opts.stdin_mode = process_pipe
	opts.stdout_mode = process_pipe
	opts.stderr_mode = process_null
	process* p = process_spawn(c"bin/wlsp", argv, opts)
	asserts(c"bin/wlsp spawned", p != 0)
	frame_reader* r = frame_reader_new(p.stdout_fd)

	# initialize
	wlt_send(p.stdin_fd, wlt_request(1, c"initialize", json_object()))
	json_value* init = wlt_recv(r)
	asserts(c"initialize answered", init != 0)
	json_value* caps = wlt_get(wlt_get(init, c"result"), c"capabilities")
	asserts(c"capabilities present", caps != 0)
	json_value* hover_cap = wlt_get(caps, c"hoverProvider")
	asserts(c"hoverProvider true", (hover_cap != 0) && (hover_cap.type == json_type_bool()) && (hover_cap.int_value == 1))
	json_value* def_cap = wlt_get(caps, c"definitionProvider")
	asserts(c"definitionProvider true", (def_cap != 0) && (def_cap.type == json_type_bool()) && (def_cap.int_value == 1))
	int sync_kind = wlt_num(wlt_get(caps, c"textDocumentSync"), c"change")
	assert_equal(1, sync_kind)
	json_free(init)

	wlt_send(p.stdin_fd, wlt_notify(c"initialized", json_object()))

	# didOpen a clean document -> empty diagnostics
	wlt_send(p.stdin_fd, wlt_notify(c"textDocument/didOpen", wlt_did_open_params(clean_uri, wlt_clean)))
	json_value* d1 = wlt_recv(r)
	asserts(c"clean diagnostics message", d1 != 0)
	assert_strings_equal(c"textDocument/publishDiagnostics", wlt_str(d1, c"method"))
	json_value* p1 = wlt_get(d1, c"params")
	assert_strings_equal(clean_uri, wlt_str(p1, c"uri"))
	json_value* diags1 = wlt_get(p1, c"diagnostics")
	asserts(c"clean diagnostics is an array", (diags1 != 0) && (diags1.type == json_type_array()))
	assert_equal(0, json_array_length(diags1))
	json_free(d1)

	# didOpen a document with an unknown symbol -> one error diagnostic
	wlt_send(p.stdin_fd, wlt_notify(c"textDocument/didOpen", wlt_did_open_params(bad_uri, wlt_bad)))
	json_value* d2 = wlt_recv(r)
	asserts(c"bad diagnostics message", d2 != 0)
	json_value* p2 = wlt_get(d2, c"params")
	assert_strings_equal(bad_uri, wlt_str(p2, c"uri"))
	json_value* diags2 = wlt_get(p2, c"diagnostics")
	asserts(c"one diagnostic for the bad file", (diags2 != 0) && (json_array_length(diags2) >= 1))
	json_value* diag0 = json_array_get(diags2, 0)
	assert_equal(1, wlt_num(diag0, c"severity"))
	assert_contains(wlt_str(diag0, c"message"), c"nope_sym")
	# Range is 0-based: 'nope_sym' sits on source line 4 -> LSP line 3.
	json_value* range0 = wlt_get(diag0, c"range")
	assert_equal(3, wlt_num(wlt_get(range0, c"start"), c"line"))
	json_free(d2)

	# hover over the call 'helper' on source line 9 (LSP line 8), col 8
	wlt_send(p.stdin_fd, wlt_request(2, c"textDocument/hover", wlt_position_params(clean_uri, 8, 8)))
	json_value* h = wlt_recv(r)
	asserts(c"hover answered", h != 0)
	json_value* hc = wlt_get(wlt_get(h, c"result"), c"contents")
	char* hv = wlt_str(hc, c"value")
	asserts(c"hover has contents value", hv != 0)
	assert_contains(hv, c"helper")
	assert_contains(hv, c"function")
	# the function's contract clauses, as written
	assert_contains(hv, c"\x0a\x09requires x >= 0\x0a\x09ensures result > x\x0a")
	json_free(h)

	# definition of the same 'helper' -> its declaration on LSP line 2
	wlt_send(p.stdin_fd, wlt_request(3, c"textDocument/definition", wlt_position_params(clean_uri, 8, 8)))
	json_value* def = wlt_recv(r)
	asserts(c"definition answered", def != 0)
	json_value* loc = wlt_get(def, c"result")
	asserts(c"definition has a location", (loc != 0) && (loc.type == json_type_object()))
	assert_strings_equal(clean_uri, wlt_str(loc, c"uri"))
	json_value* drange = wlt_get(loc, c"range")
	assert_equal(2, wlt_num(wlt_get(drange, c"start"), c"line"))
	json_free(def)

	# shutdown then exit
	wlt_send(p.stdin_fd, wlt_request(4, c"shutdown", json_object()))
	json_value* sh = wlt_recv(r)
	asserts(c"shutdown answered", sh != 0)
	json_value* sh_result = wlt_get(sh, c"result")
	asserts(c"shutdown result is null", (sh_result != 0) && (sh_result.type == json_type_null()))
	json_free(sh)

	wlt_send(p.stdin_fd, wlt_notify(c"exit", json_object()))
	int code = process_wait(p)
	assert_equal(0, code)

	frame_reader_free(r)
	free(cast(char*, opts))
	free(cast(char*, argv))
