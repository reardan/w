# Base HTTP/1.1 server (issue #235, phase 2 of the http_server framework
# plan 08 phase 3 mentions). Layers a ServerContext (bind/listen/accept
# loop, request parsing, a minimal response writer) over
# libs/standard/web/connection.w's ConnectionContext, composing
# libs/standard/net/tls.w's tls_accept for https:// exactly the way
# examples/web/https_server.w's raw-socket demo did by hand -- one
# accept loop, one request-parsing/response-writing code path, serving
# both http and https depending only on whether ServerContext was given
# a cert/key.
#
# Concurrency: server_context_accept_loop and server_context_serve_tasks
# serve connections concurrently on the task runtime (lib/task.w,
# docs/projects/async.md): one task per connection, non-blocking
# sockets, and the same straight-line parser and handlers -- the
# connection and TLS layers park the connection's task through
# lib/io_wait.w instead of blocking the thread, so a slow client never
# holds up another connection. Handlers then interleave at I/O points
# (and may use task awaits themselves), so a handler that blocks the
# thread or burns CPU stalls every connection; hand such work to
# task_spawn_blocking (lib/task_runtime.w) or a worker process.
#
# Resource bounds: at most s.max_open_connections connections are served
# at once (server_default_max_open_connections; further ones wait in the
# listen backlog until a slot frees), every read/write wait is bounded by
# s.timeout_ms, and each request -- request line, headers and body --
# must arrive within s.request_timeout_ms (server_default_request_timeout_ms)
# or the connection gets a 408 and is closed, so a client dribbling one
# byte per wait cannot hold a slot forever. Header blocks are capped at
# http_max_header_bytes, http_max_header_count lines and
# connection_max_line_bytes per line (431).
#
# Request parsing mirrors http_client.w's response parser (issue #200)
# wherever the shapes line up: header lines share http_store_header_into,
# Content-Length parsing reuses http_parse_content_length, chunked
# bodies reuse http_parse_chunk_size, and the http_header struct backs
# ServerResponse's header list. Requests are read here as one already-
# parsed value (method, target, path, query, headers, a fully buffered
# body) -- there is no streaming request body reader in this phase.
#
# Phase 3-5 (issue #235): RequestContext -- a higher-level handler seam
# layered ON TOP of the phase 1-2 pieces above, not a replacement for
# them. ServerContext.handler/server_handler_fn (a plain ServerRequest*
# -> ServerResponse* function) is untouched and stays fully supported:
# every phase 1-2 handler and test keeps working unmodified. A
# ServerContext that registers at least one server_route(), though,
# switches that context's dispatch to the RequestContext path for
# every request: build one RequestContext per request (wrapping the
# already-parsed ServerRequest, an accumulating ServerResponse, and the
# ConnectionContext), find the first matching route (or fall back to a
# 404), call its request_handler_fn, then flush the response. This
# additive design -- opt in by calling server_route, otherwise byte-
# identical old behavior -- means the routing/RequestContext layer never
# has to reconcile with the existing server_handler_fn call sites in
# this file's own tests.
#
# RequestContext gives a handler: parsed-request access (method, path,
# a real URL* target reconstructed from the Host header + origin-form
# request-target via url_parse, headers, body), a buffered response
# writer (set_status/set_header/write_body, sent as one Content-Length
# response when the handler returns), and an opt-in streaming mode
# (request_context_begin_stream sends the status line + headers
# immediately -- Transfer-Encoding: chunked unless the handler already
# set its own Content-Length -- and every later write_body call goes
# straight to the connection as a chunk or raw bytes). request_query_param
# looks up a percent-decoded key in the URL's query string;
# request_context_text/request_context_json are one-call static-body
# shortcuts. server_route(ctx, method_or_star, pattern, handler,
# user_data) registers a route: method is an exact (case-sensitive)
# match or "*" for any method; pattern is an exact match, or (with a
# trailing '*') a prefix match with the '*' stripped. Routes are tried
# in registration order; the first match wins; no match writes the
# built-in 404 (request_context_text via server_default_not_found_handler).
#
# This stays a small base framework, not a web framework: no path
# params, no middleware chain, no static-file layer -- see the issue's
# higher-layer list for what's explicitly out of scope here.
#
# NAMING: ServerContext, ServerRequest, ServerResponse, and RequestContext
# are PascalCase, matching ConnectionContext (libs/standard/web/connection.w)
# and URL (libs/standard/web/urlparse.w) -- see connection.w's module
# doc for the full rationale. server_handler_fn and request_handler_fn,
# like the codebase's other function-pointer typedefs (lib/event_loop.w's
# event_fd_cb, lib/json_rpc.w's jsonrpc_handler, lib/thread.w's
# thread_fn), stay snake_case: the PascalCase convention marks struct
# *types* in this framework's public surface, not callback aliases. All
# function names stay snake_case throughout, as everywhere else in the
# codebase.
#
# Public API:
#   type server_handler_fn = fn(ServerRequest*, void*) -> ServerResponse*
#   type request_handler_fn = fn(RequestContext*, void*) -> void
#
#   ServerContext* server_context_new(char* bind_ip, int port, server_handler_fn* handler, void* handler_context)
#   void server_context_set_tls(ServerContext* s, char* cert_path, char* key_path)
#   int server_context_bind(ServerContext* s)          0 on failure (s.error set)
#   int server_context_port(ServerContext* s)           the bound port (for port 0 binds)
#   int server_context_accept_loop(ServerContext* s, int max_connections)  connections served (concurrently)
#   int server_context_serve_tasks(ServerContext* s, int max_connections)  same, concurrently
#   generator int server_accept_task(ServerContext* s, int max_connections)  the task behind it
#   void server_context_close(ServerContext* s)
#   void server_context_free(ServerContext* s)
#   void server_route(ServerContext* s, char* method, char* pattern, request_handler_fn* handler, void* user_data)
#
#   char* server_request_header(ServerRequest* req, char* name)
#   int server_request_wants_keep_alive(ServerRequest* req)
#
#   ServerResponse* server_response_new(int status)
#   void server_response_add_header(ServerResponse* resp, char* name, char* value)
#   void server_response_set_body(ServerResponse* resp, char* body, int body_len)
#   void server_response_append_body(ServerResponse* resp, char* body, int body_len)
#   void server_response_set_text(ServerResponse* resp, char* text)
#   void server_response_free(ServerResponse* resp)
#
#   char* request_context_method(RequestContext* rc)
#   char* request_context_path(RequestContext* rc)
#   char* request_context_header(RequestContext* rc, char* name)
#   char* request_context_body(RequestContext* rc)  /  int request_context_body_len(RequestContext* rc)
#   URL* request_context_url(RequestContext* rc)      0 for a non-origin-form target
#   char* request_query_param(RequestContext* rc, char* name)   malloc'd, or 0
#   void request_context_set_status(RequestContext* rc, int status)
#   void request_context_set_header(RequestContext* rc, char* name, char* value)
#   void request_context_write_body(RequestContext* rc, char* data, int len)
#   void request_context_begin_stream(RequestContext* rc)
#   void request_context_end_stream(RequestContext* rc)
#   void request_context_text(RequestContext* rc, int status, char* text)
#   void request_context_json(RequestContext* rc, int status, char* json_text)
#
#   int server_error_*()  /  char* server_error_string(int code)  /  int server_error_to_status(int code)
#   char* server_static_path(char* root, char* request_path)   malloc'd file path under root, or 0
import lib.lib
import lib.str
import lib.net
import lib.container
import structures.string
import lib.task
import lib.task_io
import libs.standard.web.connection
import libs.standard.web.http_client
import libs.standard.web.urlparse
import libs.standard.net.tls
import lib.mem
import lib.path


# One parsed request. target is the raw request-target off the request
# line ("/path?query", "*", or an absolute-form URL for a proxy request
# -- this server does not resolve absolute-form specially, it is kept
# verbatim in target/path); path/query are only meaningful when target
# begins with '/' (origin-form), which is what every test and the
# examples use. headers maps lowercased names to values (duplicates
# joined with ", ", exactly like http_response.headers). body is
# malloc'd and NUL-terminated (body_len excludes the terminator), "" /
# 0 when the request has no body. error is a server_error_* code, 0 on
# a cleanly parsed request.
struct ServerRequest:
	char* method
	char* target
	char* path
	char* query
	int http_minor
	map[char*, char*] headers
	char* body
	int body_len
	int error


# A handler's response: status, headers (name/value pairs, appended in
# order), and a fully buffered body. server_write_response adds
# Content-Length and Connection headers when the handler did not supply
# its own.
struct ServerResponse:
	int status
	list[http_header*] headers
	char* body
	int body_len


# request, handler_context -> response (never 0; a handler that cannot
# produce a real response should still return e.g. server_response_new(500)).
type server_handler_fn = fn(ServerRequest*, void*) -> ServerResponse*


# One request/response cycle handed to a routed handler (phase 3-5): the
# already-parsed request, an accumulating response, and a borrowed
# ConnectionContext for streaming writes. url is the request-target
# lazily parsed into a real URL* (cached; see request_context_url).
# keep_alive starts as the connection's current verdict and can be
# pulled to 0 by a handler-supplied "Connection: close" header (buffered
# or streaming). stream_started/stream_chunked/responded track streaming
# state -- see request_context_begin_stream/write_body/end_stream.
struct RequestContext:
	ServerRequest* request
	ServerResponse* response
	ConnectionContext* conn
	URL* url
	int keep_alive
	int stream_started
	int stream_chunked
	int responded


# request, user_data -> void: the handler writes its response through
# rc (set_status/set_header/write_body, or the streaming methods)
# instead of returning it. Registered per-route via server_route.
type request_handler_fn = fn(RequestContext*, void*) -> void


# One registered route (phase 4). method is an exact (case-sensitive)
# match against the request method, or "*" for any method. pattern is
# an exact match against the request path unless it ends with '*', in
# which case is_prefix is set and prefix (pattern with the trailing '*'
# stripped) is matched as a prefix -- see server_route_matches.
struct ServerRoute:
	char* method
	char* pattern
	int is_prefix
	char* prefix
	request_handler_fn* handler
	void* user_data


# Server-wide config and listener state. bind_ip/port/backlog/timeout_ms
# and handler/handler_context are set by server_context_new; cert_path/
# key_path (set via server_context_set_tls) switch server_context_bind
# to also build a tls_server_config, and every accepted connection then
# completes tls_accept before requests are parsed -- one accept loop,
# one request-parsing/response-writing path serves both transports.
# routes is empty until server_route is called; once non-empty, every
# request on this context dispatches through the RequestContext/routing
# path instead of calling handler/handler_context directly (see
# server_serve_connection).
struct ServerContext:
	char* bind_ip
	int port
	int backlog
	int timeout_ms
	char* cert_path
	char* key_path
	int is_tls
	server_handler_fn* handler
	void* handler_context
	list[ServerRoute*] routes
	int listener_fd
	tls_server_config* tls_cfg
	int error
	# Resource bounds (see the module doc); set after server_context_new.
	# max_open_connections <= 0 and request_timeout_ms <= 0 disable
	# the respective bound.
	int max_open_connections
	int request_timeout_ms
	# Connections currently being served by server_accept_task.
	int open_connections


const int server_default_timeout_ms = 30000
const int server_default_request_timeout_ms = 60000
const int server_default_max_open_connections = 256
const int server_default_backlog = 16


/* Error codes. Deliberately disjoint from connection.w's
   connection_error_* range (0-3): server_read_request/server_read_headers
   translate a ConnectionContext failure into one of these, and also pass
   headers_too_large/bad_chunk straight through to
   connection_context_read_line's oversize_error parameter, so the two
   small enums must never collide on a shared value. */

const int server_error_none = 0
const int server_error_bind = 100
const int server_error_timeout = 101
const int server_error_bad_request = 102
const int server_error_headers_too_large = 103
const int server_error_body_too_large = 104
const int server_error_bad_chunk = 105
const int server_error_not_implemented = 106
const int server_error_tls = 107


char* server_error_string(int code):
	if (code == server_error_none): return c""
	if (code == server_error_bind): return c"bind/listen failed"
	if (code == server_error_timeout): return c"timed out"
	if (code == server_error_bad_request): return c"malformed request"
	if (code == server_error_headers_too_large): return c"request headers too large"
	if (code == server_error_body_too_large): return c"request body too large"
	if (code == server_error_bad_chunk): return c"malformed chunked body"
	if (code == server_error_not_implemented): return c"unsupported transfer-encoding"
	if (code == server_error_tls): return c"TLS handshake failed"
	return c"unknown error"


# HTTP status this server writes back for a request-level failure.
int server_error_to_status(int code):
	if (code == server_error_timeout): return 408
	if (code == server_error_headers_too_large): return 431
	if (code == server_error_body_too_large): return 413
	if (code == server_error_not_implemented): return 501
	return 400


/* Status reason phrases (advisory only -- http_client.w's
   http_parse_status_line does not inspect them beyond the space that
   follows the 3-digit code). Covers the codes this framework and its
   handlers are likely to use; anything else falls back to its class. */

char* server_status_text(int status):
	switch (status):
		case 200: return c"OK"
		case 201: return c"Created"
		case 204: return c"No Content"
		case 301: return c"Moved Permanently"
		case 302: return c"Found"
		case 304: return c"Not Modified"
		case 400: return c"Bad Request"
		case 404: return c"Not Found"
		case 405: return c"Method Not Allowed"
		case 408: return c"Request Timeout"
		case 411: return c"Length Required"
		case 413: return c"Payload Too Large"
		case 431: return c"Request Header Fields Too Large"
		case 500: return c"Internal Server Error"
		case 501: return c"Not Implemented"
		case 503: return c"Service Unavailable"
	if (status < 300): return c"OK"
	if (status < 400): return c"Redirect"
	if (status < 500): return c"Error"
	return c"Server Error"


/* ServerRequest */

ServerRequest* server_request_new():
	ServerRequest* req = new ServerRequest()
	req.method = 0
	req.target = 0
	req.path = 0
	req.query = 0
	req.http_minor = 1
	req.headers = new map[char*, char*]
	req.body = strclone(c"")
	req.body_len = 0
	req.error = 0
	return req


void server_request_free(ServerRequest* req):
	if (req == 0): return
	if (req.method != 0): free(req.method)
	if (req.target != 0): free(req.target)
	if (req.path != 0): free(req.path)
	if (req.query != 0): free(req.query)
	list[char*] keys = req.headers.keys()
	for char* key in keys:
		char* value = req.headers[key]
		free(value)
	list_free[char*](keys)
	map_free[char*, char*](req.headers)
	if (req.body != 0): free(req.body)
	free(req)


# Case-insensitive header lookup. Returns the stored value (owned by
# the request; do not free) or 0 when absent.
char* server_request_header(ServerRequest* req, char* name):
	if (req == 0): return 0
	char* lower = strclone(name)
	int i = 0
	while (lower[i] != 0):
		lower[i] = http_lower_char(lower[i] & 255)
		i = i + 1
	char* value = req.headers.get(lower, 0)
	free(lower)
	return value


# Whether the client's request allows the connection to stay open after
# the response (RFC 9112 9.3, mirroring http_client.w's
# http_response_keep_alive on the request side): HTTP/1.1 defaults to
# keep-alive unless "Connection: close" is present; HTTP/1.0 defaults to
# close unless "Connection: keep-alive" is present.
int server_request_wants_keep_alive(ServerRequest* req):
	char* connection = server_request_header(req, c"connection")
	if (req.http_minor >= 1):
		if (connection == 0): return 1
		if (http_value_has_token(connection, c"close") != 0): return 0
		return 1
	if (connection == 0): return 0
	return http_value_has_token(connection, c"keep-alive")


/* ServerResponse */

ServerResponse* server_response_new(int status):
	ServerResponse* resp = new ServerResponse(status, new list[http_header*], 0, 0)
	return resp


# Appends a response header; name and value are copied.
void server_response_add_header(ServerResponse* resp, char* name, char* value):
	http_header* h = new http_header(strclone(name), strclone(value))
	resp.headers.push(h)


char* server_response_get_header(ServerResponse* resp, char* name):
	for http_header* h in resp.headers:
		if (http_str_ieq(h.name, name) != 0): return h.value
	return 0


# Copies body_len bytes from body (which the caller keeps ownership of
# and may free or reuse immediately afterwards).
void server_response_set_body(ServerResponse* resp, char* body, int body_len):
	if (resp.body != 0): free(resp.body)
	if (body_len <= 0):
		resp.body = strclone(c"")
		resp.body_len = 0
		return
	char* copy = mem_dup(body, body_len)
	resp.body = copy
	resp.body_len = body_len


void server_response_set_text(ServerResponse* resp, char* text):
	server_response_set_body(resp, text, strlen(text))


# Appends body_len bytes to the response body, growing it (the caller
# keeps ownership of body and may free or reuse it immediately
# afterwards) -- the accumulate-vs-overwrite counterpart of
# server_response_set_body. Used by request_context_write_body's
# buffered mode, where a handler may call write_body more than once.
void server_response_append_body(ServerResponse* resp, char* body, int body_len):
	if (body_len <= 0): return
	int old_len = resp.body_len
	char* combined = cast(char*, malloc(old_len + body_len + 1))
	mem_copy(combined, resp.body, old_len)
	for j in range(body_len): combined[old_len + j] = body[j]
	combined[old_len + body_len] = 0
	if (resp.body != 0): free(resp.body)
	resp.body = combined
	resp.body_len = old_len + body_len


void server_response_free(ServerResponse* resp):
	if (resp == 0): return
	for http_header* h in resp.headers:
		free(h.name)
		free(h.value)
		free(h)
	list_free[http_header*](resp.headers)
	if (resp.body != 0): free(resp.body)
	free(resp)


/* Request-line + header + body parsing */

# "METHOD SP target SP HTTP/1.<0|1>", one space exactly between each
# part (RFC 9112 3). Fills req.method/target/http_minor. Returns 1/0.
int server_parse_request_line(char* line, ServerRequest* req):
	int i = 0
	while ((line[i] != 0) && (line[i] != ' ')): i = i + 1
	if ((line[i] != ' ') || (i == 0)): return 0
	char* method = substring(line, 0, i)
	int target_start = i + 1
	i = target_start
	while ((line[i] != 0) && (line[i] != ' ')): i = i + 1
	if ((line[i] != ' ') || (i == target_start)):
		free(method)
		return 0
	char* target = substring(line, target_start, i)
	char* version = line + i + 1
	if (http_is_token(method) == 0):
		free(method)
		free(target)
		return 0
	if (http_url_part_clean(target) == 0):
		free(method)
		free(target)
		return 0
	int minor = 0
	if (strcmp(version, c"HTTP/1.1") == 0): minor = 1
	else if (strcmp(version, c"HTTP/1.0") == 0): minor = 0
	else:
		free(method)
		free(target)
		return 0
	req.method = method
	req.target = target
	req.http_minor = minor
	return 1


# Splits req.target into req.path/req.query at the first '?', for
# origin-form targets ("/path?query"); a target that does not start
# with '/' (asterisk-form "*", or an absolute-form proxy target) is
# kept whole as path with an empty query.
void server_split_target(ServerRequest* req):
	char* target = req.target
	if (target[0] != '/'):
		req.path = strclone(target)
		req.query = strclone(c"")
		return
	int i = 0
	while ((target[i] != 0) && (target[i] != '?')): i = i + 1
	req.path = substring(target, 0, i)
	if (target[i] == '?'): req.query = strclone(target + i + 1)
	else: req.query = strclone(c"")


# Translates a ConnectionContext-level read failure (from
# connection_context_read_line/read/read_exact) into a server_error_*
# code and stores it on req. Handles the three connection_error_* values
# read/fill can set, plus a server_error_* value already passed straight
# through via read_line's oversize_error parameter (headers_too_large,
# bad_chunk), and a clean mid-line EOF (c.error == 0).
void server_note_read_failure(ConnectionContext* c, ServerRequest* req):
	if (c.error == connection_error_timeout): req.error = server_error_timeout
	else if (c.error == server_error_headers_too_large): req.error = server_error_headers_too_large
	else if (c.error == server_error_bad_chunk): req.error = server_error_bad_chunk
	else: req.error = server_error_bad_request


# Reads header lines up to the blank terminator line into req.headers,
# bounded by http_max_header_bytes total and http_max_header_count lines
# (mirrors http_client.w's http_read_head inner loop; one line is capped
# at connection_max_line_bytes by the reader). Any of the three fails
# with server_error_headers_too_large (431). Returns 1, or 0 with
# req.error set.
int server_read_headers(ConnectionContext* c, ServerRequest* req):
	string_builder* line = string_new()
	int total = 0
	int count = 0
	int in_block = 1
	int ok = 1
	while (in_block != 0):
		int got = connection_context_read_line(c, line, server_error_headers_too_large)
		if (got <= 0):
			server_note_read_failure(c, req)
			ok = 0
			in_block = 0
		else if (line.length == 0): in_block = 0
		else:
			total = total + line.length + 2
			count = count + 1
			if ((total > http_max_header_bytes) || (count > http_max_header_count)):
				req.error = server_error_headers_too_large
				ok = 0
				in_block = 0
			else if (http_store_header_into(req.headers, line.data, line.length) == 0):
				req.error = server_error_bad_request
				ok = 0
				in_block = 0
	string_free(line)
	return ok


# Consumes trailer lines after a chunked body's terminal 0-size chunk.
# Contents are discarded but stay bounded. Returns 1, or 0 on failure.
int server_consume_trailers(ConnectionContext* c, ServerRequest* req):
	string_builder* line = string_new()
	int total = 0
	while (1):
		int got = connection_context_read_line(c, line, server_error_headers_too_large)
		if (got <= 0):
			server_note_read_failure(c, req)
			string_free(line)
			return 0
		if (line.length == 0):
			string_free(line)
			return 1
		total = total + line.length + 2
		if (total > http_max_header_bytes):
			req.error = server_error_headers_too_large
			string_free(line)
			return 0
	return 0


# Reads a chunked request body (RFC 9112 7.1) into out, bounded by
# http_max_body_bytes() total. Chunk-size parsing reuses http_client.w's
# http_parse_chunk_size. Returns 1, or 0 with req.error set.
int server_read_chunked_body(ConnectionContext* c, ServerRequest* req, string_builder* out):
	int chunk_first = 1
	int total = 0
	while (1):
		if (chunk_first == 0):
			if (connection_context_expect_crlf(c) == 0):
				if (c.error != 0): server_note_read_failure(c, req)
				else: req.error = server_error_bad_chunk
				return 0
		chunk_first = 0
		string_builder* line = string_new()
		int got = connection_context_read_line(c, line, server_error_bad_chunk)
		if (got <= 0):
			server_note_read_failure(c, req)
			string_free(line)
			return 0
		int size = http_parse_chunk_size(line.data)
		string_free(line)
		if (size < 0):
			req.error = server_error_bad_chunk
			return 0
		if (size == 0): return server_consume_trailers(c, req)
		total = total + size
		if (total > http_max_body_bytes):
			req.error = server_error_body_too_large
			return 0
		char* buf = cast(char*, malloc(size))
		int ok = connection_context_read_exact(c, buf, size)
		if (ok != 0): string_append_bytes(out, buf, size)
		free(buf)
		if (ok == 0):
			server_note_read_failure(c, req)
			return 0
	return 0


# Reads exactly length bytes of a Content-Length-delimited body into out.
# Returns 1, or 0 with req.error set.
int server_read_length_body(ConnectionContext* c, ServerRequest* req, string_builder* out, int length):
	char* buf = cast(char*, malloc(length))
	int ok = connection_context_read_exact(c, buf, length)
	if (ok != 0): string_append_bytes(out, buf, length)
	free(buf)
	if (ok == 0): server_note_read_failure(c, req)
	return ok


# Reads one full request off c: the request-line, headers, and (per
# Content-Length or "Transfer-Encoding: chunked") a fully buffered body.
# Returns 0 only for a clean idle close between requests (no bytes at
# all for a new request-line -- the normal end of a keep-alive
# connection); otherwise always returns a ServerRequest, with .error set
# to a server_error_* code on any parse/transport failure.
ServerRequest* server_read_request(ConnectionContext* c):
	string_builder* line = string_new()
	int got = connection_context_read_line(c, line, server_error_headers_too_large)
	if (got == 0):
		string_free(line)
		return 0
	ServerRequest* req = server_request_new()
	if (got < 0):
		server_note_read_failure(c, req)
		string_free(line)
		return req
	if (server_parse_request_line(line.data, req) == 0):
		string_free(line)
		req.error = server_error_bad_request
		return req
	string_free(line)
	server_split_target(req)
	if (server_read_headers(c, req) == 0):
		return req
	if (req.http_minor >= 1):
		# RFC 9112 3.2: an HTTP/1.1 request must carry exactly one Host
		# header; http_store_header_into already joins duplicates with
		# ", " so a duplicate Host still fails downstream (as an invalid
		# authority) rather than silently picking one.
		if (server_request_header(req, c"host") == 0):
			req.error = server_error_bad_request
			return req
	char* te = server_request_header(req, c"transfer-encoding")
	char* cl = server_request_header(req, c"content-length")
	if ((te != 0) && (cl != 0)):
		# Ambiguous framing (RFC 9112 6.3 request smuggling hardening):
		# fail closed rather than guess which header the peer meant.
		req.error = server_error_bad_request
		return req
	if (te != 0):
		char* trimmed = http_trimmed_value(te, 0, strlen(te))
		int is_chunked = http_str_ieq(trimmed, c"chunked")
		free(trimmed)
		if (is_chunked == 0):
			req.error = server_error_not_implemented
			return req
		string_builder* body = string_new()
		if (server_read_chunked_body(c, req, body) == 0):
			string_free(body)
			return req
		req.body = body.data
		req.body_len = body.length
		free(body)
	else if (cl != 0):
		int length = http_parse_content_length(cl)
		if (length < 0):
			req.error = server_error_bad_request
			return req
		if (length > 0):
			string_builder* body = string_new()
			if (server_read_length_body(c, req, body, length) == 0):
				string_free(body)
				return req
			req.body = body.data
			req.body_len = body.length
			free(body)
	c.keep_alive = server_request_wants_keep_alive(req)
	return req


/* Response writing */

# Writes the status line, headers (adding Content-Length and Connection
# when the handler did not supply its own), and body. Mirrors
# http_client.w's http_send_request. Returns 1, or 0 with c.error set.
@must_use("0 means the response was not sent")
int server_write_response(ConnectionContext* c, ServerResponse* resp, int keep_alive):
	string_builder* out = string_new()
	string_append(out, c"HTTP/1.1 ")
	char* status_text = itoa(resp.status)
	string_append(out, status_text)
	free(status_text)
	string_append_char(out, ' ')
	string_append(out, server_status_text(resp.status))
	string_append(out, c"\x0d\x0a")
	int user_connection = 0
	int user_content_length = 0
	for http_header* h in resp.headers:
		string_append(out, h.name)
		string_append(out, c": ")
		string_append(out, h.value)
		string_append(out, c"\x0d\x0a")
		if (http_str_ieq(h.name, c"connection") != 0): user_connection = 1
		if (http_str_ieq(h.name, c"content-length") != 0): user_content_length = 1
	int body_len = 0
	if (resp.body != 0): body_len = resp.body_len
	if (user_content_length == 0):
		string_append(out, c"Content-Length: ")
		char* len_text = itoa(body_len)
		string_append(out, len_text)
		free(len_text)
		string_append(out, c"\x0d\x0a")
	if (user_connection == 0):
		if (keep_alive != 0): string_append(out, c"Connection: keep-alive\x0d\x0a")
		else: string_append(out, c"Connection: close\x0d\x0a")
	string_append(out, c"\x0d\x0a")
	if (body_len > 0): string_append_bytes(out, resp.body, body_len)
	int ok = connection_context_write_all(c, out.data, out.length)
	string_free(out)
	return ok


# Best-effort error response for a request that failed to parse (the
# connection is always closed afterwards -- a peer that sent a
# malformed request cannot be trusted to still be framing correctly).
void server_write_error(ConnectionContext* c, int error_code):
	int status = server_error_to_status(error_code)
	ServerResponse* resp = server_response_new(status)
	server_response_set_text(resp, server_status_text(status))
	server_response_add_header(resp, c"Content-Type", c"text/plain")
	# Best effort: the connection is being given up on already, and a
	# failed write leaves its reason in c.error
	_ := server_write_response(c, resp, 0)
	server_response_free(resp)


/* RequestContext (phase 3) */

# Wraps an already-parsed request (server_read_request) and the
# connection it arrived on. Takes ownership of req (released together
# with the response by request_context_free); conn is borrowed.
RequestContext* request_context_new(ServerRequest* req, ConnectionContext* conn):
	RequestContext* rc = new RequestContext()
	rc.request = req
	rc.response = server_response_new(200)
	rc.conn = conn
	rc.url = 0
	rc.keep_alive = conn.keep_alive
	rc.stream_started = 0
	rc.stream_chunked = 0
	rc.responded = 0
	return rc


void request_context_free(RequestContext* rc):
	if (rc == 0): return
	server_request_free(rc.request)
	server_response_free(rc.response)
	if (rc.url != 0): url_free(rc.url)
	free(rc)


char* request_context_method(RequestContext* rc):
	return rc.request.method


# The request-target's path component (server_split_target already
# split it off the raw target; see ServerRequest's doc comment for the
# origin-form-only caveat). This is what server_route matches against.
char* request_context_path(RequestContext* rc):
	return rc.request.path


char* request_context_header(RequestContext* rc, char* name):
	return server_request_header(rc.request, name)


char* request_context_body(RequestContext* rc):
	return rc.request.body


int request_context_body_len(RequestContext* rc):
	return rc.request.body_len


# The request-target parsed into a real URL, by combining this
# connection's scheme (https when it completed a TLS handshake, http
# otherwise) with the Host header and the raw request-target through
# url_parse -- so a handler sees the same URL type http_client.w hands
# back on the client side. Parsed once per request and cached. Returns
# 0 for a target that is not origin-form (asterisk-form "*", or an
# absolute-form proxy target -- see ServerRequest's doc comment; every
# handler in this framework's own tests and examples uses origin-form)
# or when the Host header is missing on an HTTP/1.0 request with no
# usable authority.
URL* request_context_url(RequestContext* rc):
	if (rc.url != 0): return rc.url
	char* host = server_request_header(rc.request, c"host")
	string_builder* text = string_new()
	if (rc.conn.tls != 0): string_append(text, c"https://")
	else: string_append(text, c"http://")
	if (host != 0): string_append(text, host)
	else: string_append(text, c"localhost")
	string_append(text, rc.request.target)
	rc.url = url_parse(text.data)
	string_free(text)
	return rc.url


# Percent-decoded lookup of name in the request's query string, via
# request_context_url. Returns a malloc'd value the caller frees, or 0
# when the key is absent, the target didn't parse as a URL, or the
# value contains an invalid percent-escape.
char* request_query_param(RequestContext* rc, char* name):
	URL* u = request_context_url(rc)
	if (u == 0): return 0
	return url_query_param(u.query, name)


# Sets the response status. A no-op once request_context_begin_stream
# has already sent the status line (the wire bytes are already gone).
void request_context_set_status(RequestContext* rc, int status):
	if (rc.stream_started != 0): return
	rc.response.status = status


# Appends a response header. A no-op once streaming has begun, for the
# same reason as request_context_set_status.
void request_context_set_header(RequestContext* rc, char* name, char* value):
	if (rc.stream_started != 0): return
	server_response_add_header(rc.response, name, value)


# Minimal-width hex digits (no "0x" prefix, no leading zeros) for a
# chunk-size line -- http_max_chunk_size() bounds len well under 2^28,
# so 8 digits is always enough.
char* request_context_chunk_size_hex(int n):
	char* s = cast(char*, malloc(9))
	int i = 0
	if (n == 0):
		s[i] = '0'
		i = i + 1
	while (n > 0):
		int d = n & 15
		if (d < 10): s[i] = d + '0'
		else: s[i] = d - 10 + 'a'
		i = i + 1
		n = n >> 4
	s[i] = 0
	reverse(s)
	return s


# Writes one chunk (RFC 9112 7.1: size-in-hex CRLF, data, CRLF). A
# non-positive len is a no-op -- an empty chunk would be mistaken for
# the terminal chunk that ends the body.
void request_context_write_chunk(ConnectionContext* c, char* data, int len):
	if (len <= 0): return
	string_builder* out = string_new()
	char* size_hex = request_context_chunk_size_hex(len)
	string_append(out, size_hex)
	free(size_hex)
	string_append(out, c"\x0d\x0a")
	string_append_bytes(out, data, len)
	string_append(out, c"\x0d\x0a")
	connection_context_write_all(c, out.data, out.length)
	string_free(out)


# Switches this response to streaming mode: sends the status line and
# headers set so far immediately (Transfer-Encoding: chunked, unless
# the handler already set its own Content-Length header, in which case
# the handler is responsible for writing exactly that many bytes) --
# every later request_context_write_body call then goes straight to the
# connection instead of buffering. Idempotent: a second call is a
# no-op, so a handler that always begins a stream before writing
# doesn't need to track whether it already did.
void request_context_begin_stream(RequestContext* rc):
	if (rc.stream_started != 0): return
	rc.stream_started = 1
	char* user_connection = server_response_get_header(rc.response, c"connection")
	if (user_connection != 0):
		if (http_value_has_token(user_connection, c"close") != 0): rc.keep_alive = 0
	if (server_response_get_header(rc.response, c"content-length") == 0): rc.stream_chunked = 1
	string_builder* out = string_new()
	string_append(out, c"HTTP/1.1 ")
	char* status_text = itoa(rc.response.status)
	string_append(out, status_text)
	free(status_text)
	string_append_char(out, ' ')
	string_append(out, server_status_text(rc.response.status))
	string_append(out, c"\x0d\x0a")
	for http_header* h in rc.response.headers:
		string_append(out, h.name)
		string_append(out, c": ")
		string_append(out, h.value)
		string_append(out, c"\x0d\x0a")
	if (rc.stream_chunked != 0): string_append(out, c"Transfer-Encoding: chunked\x0d\x0a")
	if (user_connection == 0):
		if (rc.keep_alive != 0): string_append(out, c"Connection: keep-alive\x0d\x0a")
		else: string_append(out, c"Connection: close\x0d\x0a")
	string_append(out, c"\x0d\x0a")
	connection_context_write_all(rc.conn, out.data, out.length)
	string_free(out)


# Buffered mode (the default): appends to the accumulated response
# body, sent as one Content-Length-framed response when the handler
# returns (server_response_append_body -- safe to call more than
# once). Streaming mode (after request_context_begin_stream): writes
# straight to the connection, as a chunk when no Content-Length was
# set, or raw bytes when the handler supplied its own Content-Length
# and is managing the byte count itself. A non-positive len is a no-op.
void request_context_write_body(RequestContext* rc, char* data, int len):
	if (len <= 0): return
	if (rc.stream_started != 0):
		if (rc.stream_chunked != 0): request_context_write_chunk(rc.conn, data, len)
		else: connection_context_write_all(rc.conn, data, len)
		return
	server_response_append_body(rc.response, data, len)


# Finalizes a streaming response: sends the terminal 0-size chunk
# (chunked mode only -- a Content-Length-framed stream has nothing left
# to send). Begins the stream first if the handler never wrote
# anything, so a handler that calls this without ever writing still
# produces valid framing. Safe to call more than once.
void request_context_end_stream(RequestContext* rc):
	if (rc.stream_started == 0): request_context_begin_stream(rc)
	if (rc.responded != 0): return
	if (rc.stream_chunked != 0): connection_context_write_all(rc.conn, c"0\x0d\x0a\x0d\x0a", 5)
	rc.responded = 1


# Called once per request after the handler returns: finalizes a
# streaming response (a no-op if the handler already called
# request_context_end_stream), or writes the whole buffered response
# via server_write_response. Returns 1, or 0 when the connection write
# failed (the caller should stop serving this connection).
int request_context_flush(RequestContext* rc):
	if (rc.stream_started != 0):
		request_context_end_stream(rc)
		return rc.conn.error == 0
	char* user_connection = server_response_get_header(rc.response, c"connection")
	if (user_connection != 0):
		if (http_value_has_token(user_connection, c"close") != 0): rc.keep_alive = 0
	int ok = server_write_response(rc.conn, rc.response, rc.keep_alive)
	rc.responded = 1
	return ok


# Convenience shortcut: sets status + Content-Type: text/plain and
# writes the whole body in one call (buffered mode).
void request_context_text(RequestContext* rc, int status, char* text):
	request_context_set_status(rc, status)
	request_context_set_header(rc, c"Content-Type", c"text/plain")
	request_context_write_body(rc, text, strlen(text))


# Convenience shortcut: sets status + Content-Type: application/json and
# writes the whole body in one call (buffered mode). The caller is
# responsible for producing valid JSON text (e.g. via lib.json).
void request_context_json(RequestContext* rc, int status, char* json_text):
	request_context_set_status(rc, status)
	request_context_set_header(rc, c"Content-Type", c"application/json")
	request_context_write_body(rc, json_text, strlen(json_text))


/* Routing (phase 4) */

# Registers a route on s. method is an exact (case-sensitive) match
# against the request method (e.g. "GET"), or "*" for any method.
# pattern ending with '*' makes it a prefix match against the request
# path (the '*' stripped before comparing); otherwise it must match the
# path exactly. Routes are tried in registration order and the first
# match wins -- server_serve_connection falls back to
# server_default_not_found_handler (404) when nothing matches.
# handler/user_data are borrowed by the ServerContext. Registering a
# route (even just once) switches this ServerContext's dispatch from
# server_handler_fn to the RequestContext/routing path for every
# request -- see this file's module doc.
void server_route(ServerContext* s, char* method, char* pattern, request_handler_fn* handler, void* user_data):
	ServerRoute* r = new ServerRoute()
	r.method = strclone(method)
	r.pattern = strclone(pattern)
	int plen = strlen(pattern)
	if ((plen > 0) && (pattern[plen - 1] == '*')):
		r.is_prefix = 1
		r.prefix = substring(pattern, 0, plen - 1)
	else:
		r.is_prefix = 0
		r.prefix = 0
	r.handler = handler
	r.user_data = user_data
	s.routes.push(r)


int server_route_matches(ServerRoute* r, char* method, char* path):
	if (strcmp(r.method, c"*") != 0):
		if (strcmp(r.method, method) != 0): return 0
	if (r.is_prefix != 0): return starts_with(path, r.prefix)
	return strcmp(r.pattern, path) == 0


# First registered route matching method+path, or 0.
ServerRoute* server_route_find(ServerContext* s, char* method, char* path):
	for ServerRoute* r in s.routes:
		if (server_route_matches(r, method, path) != 0):
			return r
	return 0


void server_route_free(ServerRoute* r):
	free(r.method)
	free(r.pattern)
	if (r.prefix != 0): free(r.prefix)
	free(r)


# The routing path's fallback when no registered route matches.
void server_default_not_found_handler(RequestContext* rc, void* user_data):
	request_context_text(rc, 404, c"Not Found")


/* Static files */

# Maps a request path (req.path / request_context_path: origin-form,
# query already split off) to a file path under root for a handler that
# serves static files. The path is percent-decoded first (so "%2e%2e"
# is ".." and an invalid escape or "%00" is refused), then resolved
# with lib/path.w's path_join_within, which normalises "." and ".."
# and refuses any result outside root. Returns a malloc'd path the
# caller frees, or 0 when the request must not be served (answer 404
# or 403). The check is lexical: a symlink inside root that points
# outside it is still followed.
char* server_static_path(char* root, char* request_path):
	if ((root == 0) || (request_path == 0)): return 0
	char* decoded = url_unquote(request_path)
	if (decoded == 0): return 0
	char* full = path_join_within(root, decoded)
	free(decoded)
	return full


/* ServerContext */

ServerContext* server_context_new(char* bind_ip, int port, server_handler_fn* handler, void* handler_context):
	ServerContext* s = new ServerContext()
	s.bind_ip = bind_ip
	s.port = port
	s.backlog = server_default_backlog
	s.timeout_ms = server_default_timeout_ms
	s.cert_path = 0
	s.key_path = 0
	s.is_tls = 0
	s.handler = handler
	s.handler_context = handler_context
	s.routes = new list[ServerRoute*]
	s.listener_fd = (-1)
	s.tls_cfg = 0
	s.error = 0
	s.max_open_connections = server_default_max_open_connections
	s.request_timeout_ms = server_default_request_timeout_ms
	s.open_connections = 0
	return s


# Enables https: cert_path/key_path are borrowed (like http_req's TLS
# knobs), and server_context_bind builds a tls_server_config from them.
void server_context_set_tls(ServerContext* s, char* cert_path, char* key_path):
	s.cert_path = cert_path
	s.key_path = key_path
	s.is_tls = 1


int server_context_bind(ServerContext* s):
	int listener = socket_tcp_ipv4()
	if (listener < 0):
		s.error = server_error_bind
		return 0
	socket_set_reuseaddr(listener)
	if (socket_bind_ipv4(listener, ip4_from_string(s.bind_ip), s.port) < 0):
		close(listener)
		s.error = server_error_bind
		return 0
	if (socket_listen(listener, s.backlog) < 0):
		close(listener)
		s.error = server_error_bind
		return 0
	s.listener_fd = listener
	if (s.is_tls != 0):
		tls_server_config* cfg = tls_server_config_new()
		cfg.cert_chain_path = s.cert_path
		cfg.key_path = s.key_path
		s.tls_cfg = cfg
	return 1


# The bound port -- useful after binding to port 0 for a kernel-assigned
# ephemeral port, the loopback-test idiom (libs/standard/web/https_e2e_test.w's
# hs_listen).
int server_context_port(ServerContext* s):
	sockaddr_in bound
	if (socket_getsockname_ipv4(s.listener_fd, &bound) < 0): return 0
	return net_htons(bound.port)


void server_context_close(ServerContext* s):
	if (s.listener_fd >= 0):
		close(s.listener_fd)
		s.listener_fd = (-1)
	if (s.tls_cfg != 0):
		tls_server_config_free(s.tls_cfg)
		s.tls_cfg = 0


void server_context_free(ServerContext* s):
	server_context_close(s)
	for ServerRoute* r in s.routes: server_route_free(r)
	list_free[ServerRoute*](s.routes)
	free(s)


# Serves every request on one accepted connection sequentially,
# looping while both the request and the response agree the connection
# stays open, until a request fails to parse, a response fails to
# write, or the peer closes (server_read_request returns 0).
void server_serve_connection(ServerContext* s, ConnectionContext* c):
	int done = 0
	while (done == 0):
		ServerRequest* req = 0
		if ((s.request_timeout_ms > 0) && task_in_task()):
			# Whole-request deadline on top of the per-wait timeout: every
			# read of this request fails with -ETIMEDOUT (-> 408) once it
			# passes.
			task_deadline_scope request_deadline
			task_deadline_enter(&request_deadline, s.request_timeout_ms)
			req = server_read_request(c)
			task_deadline_exit(&request_deadline)
		else: req = server_read_request(c)
		if (req == 0): done = 1
		else if (req.error != 0):
			server_write_error(c, req.error)
			server_request_free(req)
			done = 1
		else if (s.routes.length > 0):
			# RequestContext/routing dispatch (phase 3-4): opted into by
			# calling server_route at least once (see the module doc and
			# ServerContext.routes' doc comment).
			RequestContext* rc = request_context_new(req, c)
			ServerRoute* route = server_route_find(s, req.method, req.path)
			if (route != 0): route.handler(rc, route.user_data)
			else: server_default_not_found_handler(rc, 0)
			int ok = request_context_flush(rc)
			int keep = rc.keep_alive
			request_context_free(rc)
			if (ok == 0): done = 1
			if (keep == 0): done = 1
		else:
			ServerResponse* resp = s.handler(req, s.handler_context)
			int keep = c.keep_alive
			if (resp == 0):
				resp = server_response_new(500)
				keep = 0
			else if (server_response_get_header(resp, c"connection") != 0):
				if (http_value_has_token(server_response_get_header(resp, c"connection"), c"close") != 0):
					keep = 0
			if (server_write_response(c, resp, keep) == 0): done = 1
			server_response_free(resp)
			server_request_free(req)
			if (keep == 0): done = 1
	connection_context_destroy(c)


# Usable stack for a connection task. The TLS handshake (X.509 parsing,
# signature checks) runs inside it, far deeper than the 64KB default.
int server_task_stack_bytes():
	return 512 * 1024


# Serves one accepted connection from inside a task. fd is already
# non-blocking; the whole TLS handshake must finish within s.timeout_ms.
void server_handle_connection(ServerContext* s, int fd, int peer_ip, int peer_port):
	tls_conn* tls = 0
	if (s.is_tls != 0):
		task_deadline_scope handshake
		task_deadline_enter(&handshake, s.timeout_ms)
		tls = tls_accept(fd, s.tls_cfg)
		task_deadline_exit(&handshake)
		if (tls == 0):
			close(fd)
			return
	ConnectionContext* c = connection_context_new(fd, s.timeout_ms, tls)
	connection_context_set_peer(c, peer_ip, peer_port)
	server_serve_connection(s, c)


# One accepted connection served inside its own task.
generator int server_connection_task(ServerContext* s, int fd, int peer_ip, int peer_port):
	server_handle_connection(s, fd, peer_ip, peer_port)


# server_connection_task that also releases its s.open_connections slot
# (server_accept_task's single-scheduler cap) when the connection ends.
generator int server_counted_connection_task(ServerContext* s, int fd, int peer_ip, int peer_port):
	server_handle_connection(s, fd, peer_ip, peer_port)
	s.open_connections = s.open_connections - 1


# The accept loop as a task: accepts connections (max_connections <= 0:
# forever) and serves each in its own task, all owned by one task
# group, so returning means every connection finished. At most
# s.max_open_connections are open at once; past that the loop stops
# accepting (the kernel backlog holds new clients) until one finishes.
# Spawn it on your own scheduler to run the server beside other tasks;
# cancelling it closes the accept loop and cancels every open
# connection. Finishes with the number of connections accepted.
generator int server_accept_task(ServerContext* s, int max_connections):
	socket_set_nonblocking(s.listener_fd)
	task_group* g = task_group_here()
	s.open_connections = 0
	int served = 0
	int stopped = 0
	while ((stopped == 0) && ((max_connections <= 0) || (served < max_connections))):
		if ((s.max_open_connections > 0) && (s.open_connections >= s.max_open_connections)):
			if (task_sleep_ms(5) < 0): stopped = 1
			continue
		sockaddr_in peer
		int conn = task_accept_from(s.listener_fd, &peer)
		if (conn < 0):
			if ((conn == task_err_cancelled()) || (conn == task_err_timed_out())): stopped = 1
			else if ((conn == -4) || (conn == -103) || (conn == -24) || (conn == -23)):
				# EINTR, ECONNABORTED, EMFILE/ENFILE: keep serving (the
				# fd-exhaustion cases recover as connections close).
				task_sleep_ms(1)
			else: stopped = 1
			continue
		s.open_connections = s.open_connections + 1
		task_group_spawn_sized(g, server_counted_connection_task(s, conn, net_htonl(peer.ip_address), net_htons(peer.port)), server_task_stack_bytes())
		served = served + 1
	task_group_wait(g)
	task_group_free(g)
	task_finish(served)


# Serve connections concurrently on a fresh task scheduler until
# max_connections were accepted and served (<= 0: forever). Returns the
# number of connections accepted.
int server_context_serve_tasks(ServerContext* s, int max_connections):
	task_scheduler* sched = task_scheduler_new()
	task* acceptor = task_spawn(sched, server_accept_task(s, max_connections))
	task_run(sched)
	int served = task_result(acceptor)
	task_scheduler_free(sched)
	return served


# Accepts and serves connections concurrently on a fresh task scheduler
# (see the module doc's concurrency note; the same as
# server_context_serve_tasks). max_connections <= 0 runs forever; a
# positive count stops after that many ACCEPTED connections (each may
# carry more than one request under keep-alive) and returns once all of
# them were served -- how the loopback tests bound the server child
# without a second control channel. Returns the number of connections
# accepted.
int server_context_accept_loop(ServerContext* s, int max_connections):
	return server_context_serve_tasks(s, max_connections)
