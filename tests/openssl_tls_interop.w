/*
openssl s_client/s_server interop harness (issue #236).

Optional / manual target: NOT part of the tests umbrella. Run it with
`./wbuild openssl_interop_test`.

This binary drives everything itself (no shell runner script; ported
from the former tools/openssl_interop_test.sh, mirroring
tests/compress_zlib_interop.w's shape of an argv-free harness that spawns
the real system tool via lib.process): it resolves `openssl` on PATH
itself (process_spawn execs directly, without a PATH search, so this
harness does the lookup the old runner script used to do), generates its
own throwaway ECDSA P-256 cert into a pid-scoped scratch dir under bin/
(the old `openssl req -x509 -newkey ec ...` invocation, but via a direct
argv vector -- no `/bin/sh`, no string interpolation of the scratch path
or any other variable data into a shell command line), then runs both
interop directions below and cleans up.

Gated on openssl being on PATH: without it, prints the same "openssl
interop OK (skipped: ...)" message the shell runner used to, and exits 0,
so the manifest entry stays safe on minimal machines.

Eighteen real handshakes: three TLS 1.3 cipher suites times X25519,
direct P-256, and P-256 via HelloRetryRequest, in both roles:
  1. client direction: spawn `openssl s_server -rev`, tls_connect to it,
     write a line, read the reversed echo.
  2. server direction: listen, spawn `openssl s_client`, tls_accept the
     connection, exchange one line each way through the client's
     stdin/stdout pipes.

Each client suite/group also runs a three-connection resumption sequence:
a full verified handshake, a resumed handshake, and rejected-ticket
fallback. This includes SHA-384 and recomputed binders after HRR.

Every wait is bounded, which is the #236 lesson: the prototype interop
harness could wedge forever in a blocking recv when its openssl peer was
never going to answer (port collision between concurrently running arch
twins, peer busy with the other twin's connection, or a protocol
mismatch), and wbuild had no per-test timeout. Here the TCP sockets get
SO_RCVTIMEO/SO_SNDTIMEO before the TLS handshake (the listener's
SO_RCVTIMEO also bounds accept), connect retries are counted, pipe reads
go through poll with a timeout, subprocess reaping uses
process_wait_or_kill, and each direction picks a fresh kernel-assigned
port instead of sharing a hardcoded one. A misbehaving peer fails the
test; it cannot hang it.
*/
import lib.lib
import lib.env
import lib.net
import lib.path
import lib.poll
import lib.process
import structures.string
import libs.standard.net.tls
import lib.dir
import lib.ci_skip


int osl_group(int mode):
	if (mode == 0): return TLS_GROUP_X25519
	return TLS_GROUP_SECP256R1


int osl_io_timeout_ms():
	return 10000


# Ask the kernel for a currently free TCP port (bind 0, read it back,
# close). The tiny reuse race is acceptable: a collision fails the test
# within the bounded timeouts instead of hanging it.
int osl_free_port():
	int fd = socket_tcp_ipv4()
	if (fd < 0): return -1
	if (socket_bind_ipv4(fd, ip4_from_string(c"127.0.0.1"), 0) < 0):
		close(fd)
		return -1
	sockaddr_in addr
	if (socket_getsockname_ipv4(fd, &addr) < 0):
		close(fd)
		return -1
	close(fd)
	return net_htons(addr.port & 65535)


# Kill (best effort) and reap the openssl subprocess, then report failure.
int osl_fail(process* p, char* msg, char* detail):
	print(c"openssl interop: ")
	print(msg)
	if (detail != 0):
		print(c": ")
		print(detail)
	print(c"\x0a")
	if (p != 0):
		process_kill(p, sigkill)
		process_wait_or_kill(p, osl_io_timeout_ms())
		process_free(p)
	return 0


int osl_bytes_equal(char* a, char* b, int n):
	for i in range(n):
		if (a[i] != b[i]): return 0
	return 1


# Connect to 127.0.0.1:port, retrying while the just-spawned server boots.
# Bounded: ~5s of attempts, then -1.
int osl_connect_retry(int port):
	for tries in range(100):
		int fd = socket_tcp_ipv4()
		if (fd < 0): return -1
		if (socket_connect_ipv4(fd, ip4_from_string(c"127.0.0.1"), port) >= 0):
			return fd
		close(fd)
		process_sleep_ms(50)
	return -1


# Direction 1: our tls_connect client against `openssl s_server -rev`.
int osl_client_direction(char* openssl_bin, char* cert, char* key, int suite, char* suite_name, int mode):
	int port = osl_free_port()
	if (port <= 0): return osl_fail(0, c"client: no free port", 0)

	char** sargv = strv_new(16)
	strv_set(sargv, 0, c"openssl")
	strv_set(sargv, 1, c"s_server")
	strv_set(sargv, 2, c"-accept")
	strv_set(sargv, 3, itoa(port))
	strv_set(sargv, 4, c"-cert")
	strv_set(sargv, 5, cert)
	strv_set(sargv, 6, c"-key")
	strv_set(sargv, 7, key)
	strv_set(sargv, 8, c"-naccept")
	strv_set(sargv, 9, c"1")
	strv_set(sargv, 10, c"-rev")
	strv_set(sargv, 11, c"-quiet")
	strv_set(sargv, 12, c"-ciphersuites")
	strv_set(sargv, 13, suite_name)
	strv_set(sargv, 14, c"-groups")
	strv_set(sargv, 15, c"X25519")
	if (mode != 0): strv_set(sargv, 15, c"P-256")

	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_pipe
	opts.stdout_mode = process_null
	opts.stderr_mode = process_null
	process* p = process_spawn(openssl_bin, sargv, opts)
	free(opts)
	if (p == 0): return osl_fail(0, c"client: spawn s_server failed", 0)

	int fd = osl_connect_retry(port)
	if (fd < 0): return osl_fail(p, c"client: connect to s_server failed", 0)
	# Bound every blocking send/recv inside the handshake and after it.
	socket_set_recv_timeout(fd, osl_io_timeout_ms())
	socket_set_send_timeout(fd, osl_io_timeout_ms())

	tls_config* cfg = tls_config_new()
	cfg.trust_store_path = cert   # explicitly trust this throwaway CA only
	if (mode == 1): cfg.key_share_group = TLS_GROUP_SECP256R1
	tls_conn* conn = tls_connect(fd, c"localhost", cfg)
	if (conn == 0):
		int r = osl_fail(p, c"client: tls_connect failed", tls_last_error(cfg))
		tls_config_free(cfg)
		close(fd)
		return r
	if (conn.cipher_suite != suite || conn.retry_seen != cast(int, mode == 2) || conn.key_group != osl_group(mode)):
		tls_close(conn)
		tls_config_free(cfg)
		close(fd)
		return osl_fail(p, c"client: wrong negotiation", 0)
	char* ping = c"ping\x0a"
	if (tls_write(conn, ping, strlen(ping)) != strlen(ping)):
		tls_close(conn)
		tls_config_free(cfg)
		close(fd)
		return osl_fail(p, c"client: tls_write failed", 0)
	char* buf = cast(char*, malloc(64))
	int got = tls_read(conn, buf, 64)
	char* want = c"gnip\x0a"   # -rev echoes the line reversed
	int ok = 0
	if (got == strlen(want)): ok = osl_bytes_equal(buf, want, got)
	free(buf)
	tls_close(conn)
	tls_config_free(cfg)
	close(fd)
	if (ok == 0): return osl_fail(p, c"client: bad -rev echo payload", 0)
	process_kill(p, sigterm)
	process_wait_or_kill(p, osl_io_timeout_ms())
	process_free(p)
	return 1


# One connection in the resumption sequence. Reading the echo also drains
# the NewSessionTicket records OpenSSL sends before application data.
int osl_resume_round(tls_config* cfg, int port, int suite, int mode, int resumed):
	int fd = osl_connect_retry(port)
	if (fd < 0): return osl_fail(0, c"resumption: connect failed", 0)
	socket_set_recv_timeout(fd, osl_io_timeout_ms())
	socket_set_send_timeout(fd, osl_io_timeout_ms())
	tls_conn* conn = tls_connect(fd, c"localhost", cfg)
	if (conn == 0):
		close(fd)
		return osl_fail(0, c"resumption: tls_connect failed", tls_last_error(cfg))
	int ok = 1
	if (conn.resumed != resumed || conn.cipher_suite != suite || conn.retry_seen != cast(int, mode == 2) || conn.key_group != osl_group(mode)):
		ok = osl_fail(0, c"resumption: wrong negotiation", 0)
	char* ping = c"ticket\x0a"
	if (ok != 0 && tls_write(conn, ping, strlen(ping)) != strlen(ping)):
		ok = osl_fail(0, c"resumption: tls_write failed", 0)
	if (ok != 0):
		char* buf = cast(char*, malloc(64))
		char* want = c"tekcit\x0a"
		int got = tls_read(conn, buf, 64)
		if (got != strlen(want)):
			ok = osl_fail(0, c"resumption: missing echo", 0)
		else:
			if (osl_bytes_equal(buf, want, got) == 0): ok = osl_fail(0, c"resumption: bad echo", 0)
		free(buf)
	tls_close(conn)
	close(fd)
	if (ok != 0 && cfg.session_cache.entries.length == 0):
		ok = osl_fail(0, c"resumption: no cached NewSessionTicket", 0)
	return ok


# Keep one OpenSSL process and one caller-owned cache across three
# connections: a verified full handshake, actual PSK-DHE resumption, then
# graceful full-handshake fallback when the server rejects a ticket.
int osl_resumption_direction(char* openssl_bin, char* cert, char* key, int suite, char* suite_name, int mode):
	int port = osl_free_port()
	if (port <= 0): return osl_fail(0, c"resumption: no free port", 0)
	char** sargv = strv_new(18)
	strv_set(sargv, 0, c"openssl")
	strv_set(sargv, 1, c"s_server")
	strv_set(sargv, 2, c"-accept")
	char* port_text = itoa(port)
	strv_set(sargv, 3, port_text)
	strv_set(sargv, 4, c"-cert")
	strv_set(sargv, 5, cert)
	strv_set(sargv, 6, c"-key")
	strv_set(sargv, 7, key)
	strv_set(sargv, 8, c"-naccept")
	strv_set(sargv, 9, c"3")
	strv_set(sargv, 10, c"-rev")
	strv_set(sargv, 11, c"-quiet")
	strv_set(sargv, 12, c"-ciphersuites")
	strv_set(sargv, 13, suite_name)
	strv_set(sargv, 14, c"-groups")
	strv_set(sargv, 15, c"X25519")
	if (mode != 0): strv_set(sargv, 15, c"P-256")
	strv_set(sargv, 16, c"-num_tickets")
	strv_set(sargv, 17, c"1")
	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_pipe
	opts.stdout_mode = process_null
	opts.stderr_mode = process_null
	process* p = process_spawn(openssl_bin, sargv, opts)
	free(opts)
	free(port_text)
	free(cast(void*, sargv))
	if (p == 0): return osl_fail(0, c"resumption: spawn s_server failed", 0)

	tls_session_cache* cache = tls_session_cache_new()
	tls_config* cfg = tls_config_new()
	cfg.trust_store_path = cert
	cfg.server_port = port
	cfg.session_cache = cache
	if (mode == 1): cfg.key_share_group = TLS_GROUP_SECP256R1
	int ok = osl_resume_round(cfg, port, suite, mode, 0)
	if (ok != 0): ok = osl_resume_round(cfg, port, suite, mode, 1)
	if (ok != 0):
		# Corrupt the opaque identity, not the PSK: the server cannot
		# decrypt this ticket and must select a fresh full handshake.
		for session in cache.entries:
			if (session.ticket_len > 0): session.ticket[0] = session.ticket[0] ^ 1
		ok = osl_resume_round(cfg, port, suite, mode, 0)
	tls_config_free(cfg)
	tls_session_cache_free(cache)
	process_kill(p, sigterm)
	process_wait_or_kill(p, osl_io_timeout_ms())
	process_free(p)
	return ok


# Direction 2: our tls_accept server against `openssl s_client`.
int osl_server_direction(char* openssl_bin, char* cert, char* key, int suite, char* suite_name, int mode):
	int lfd = socket_tcp_ipv4()
	if (lfd < 0): return osl_fail(0, c"server: socket failed", 0)
	socket_set_reuseaddr(lfd)
	if (socket_bind_ipv4(lfd, ip4_from_string(c"127.0.0.1"), 0) < 0):
		close(lfd)
		return osl_fail(0, c"server: bind failed", 0)
	sockaddr_in addr
	if (socket_getsockname_ipv4(lfd, &addr) < 0):
		close(lfd)
		return osl_fail(0, c"server: getsockname failed", 0)
	int port = net_htons(addr.port & 65535)
	if (socket_listen(lfd, 4) < 0):
		close(lfd)
		return osl_fail(0, c"server: listen failed", 0)
	# SO_RCVTIMEO on a listening socket bounds accept() as well.
	socket_set_recv_timeout(lfd, osl_io_timeout_ms())

	char** sargv = strv_new(11)
	strv_set(sargv, 0, c"openssl")
	strv_set(sargv, 1, c"s_client")
	strv_set(sargv, 2, c"-connect")
	strv_set(sargv, 3, strjoin(c"127.0.0.1:", itoa(port)))
	strv_set(sargv, 4, c"-servername")
	strv_set(sargv, 5, c"localhost")
	strv_set(sargv, 6, c"-quiet")
	strv_set(sargv, 7, c"-ciphersuites")
	strv_set(sargv, 8, suite_name)
	strv_set(sargv, 9, c"-groups")
	strv_set(sargv, 10, c"X25519")
	if (mode == 1): strv_set(sargv, 10, c"P-256")
	if (mode == 2): strv_set(sargv, 10, c"X25519:P-256")

	spawn_options* opts = spawn_options_new()
	opts.stdin_mode = process_pipe
	opts.stdout_mode = process_pipe
	opts.stderr_mode = process_null
	process* p = process_spawn(openssl_bin, sargv, opts)
	free(opts)
	if (p == 0):
		close(lfd)
		return osl_fail(0, c"server: spawn s_client failed", 0)

	int cfd = socket_accept_connection(lfd)
	close(lfd)
	if (cfd < 0): return osl_fail(p, c"server: accept failed (timeout?)", 0)
	socket_set_recv_timeout(cfd, osl_io_timeout_ms())
	socket_set_send_timeout(cfd, osl_io_timeout_ms())

	tls_server_config* scfg = tls_server_config_new()
	scfg.cert_chain_path = cert
	scfg.key_path = key
	scfg.cipher_suite = suite
	scfg.key_exchange_group = osl_group(mode)
	tls_conn* conn = tls_accept(cfd, scfg)
	if (conn == 0):
		int r = osl_fail(p, c"server: tls_accept failed", tls_server_last_error(scfg))
		tls_server_config_free(scfg)
		close(cfd)
		return r

	if (conn.cipher_suite != suite || conn.retry_seen != cast(int, mode == 2) || conn.key_group != osl_group(mode)):
		tls_close(conn)
		tls_server_config_free(scfg)
		close(cfd)
		return osl_fail(p, c"server: wrong negotiation", 0)

	# Feed one line into s_client's stdin (it forwards it over TLS after
	# the handshake); a 5-byte pipe write cannot block.
	char* pong = c"pong\x0a"
	write(p.stdin_fd, pong, strlen(pong))
	char* buf = cast(char*, malloc(64))
	int got = tls_read(conn, buf, 64)
	int ok = 0
	if (got == strlen(pong)): ok = osl_bytes_equal(buf, pong, got)
	if (ok == 0):
		free(buf)
		tls_close(conn)
		tls_server_config_free(scfg)
		close(cfd)
		return osl_fail(p, c"server: bad payload from s_client", 0)

	# Send one line back; s_client prints it on its stdout pipe.
	char* ping = c"ping\x0a"
	if (tls_write(conn, ping, strlen(ping)) != strlen(ping)):
		free(buf)
		tls_close(conn)
		tls_server_config_free(scfg)
		close(cfd)
		return osl_fail(p, c"server: tls_write failed", 0)
	ok = 0
	if (poll_single(p.stdout_fd, poll_in, osl_io_timeout_ms()) > 0):
		got = read(p.stdout_fd, buf, 64)
		if (got == strlen(ping)): ok = osl_bytes_equal(buf, ping, got)
	free(buf)
	tls_close(conn)
	tls_server_config_free(scfg)
	close(cfd)
	if (ok == 0): return osl_fail(p, c"server: s_client did not echo our line", 0)
	process_kill(p, sigterm)
	process_wait_or_kill(p, osl_io_timeout_ms())
	process_free(p)
	return 1


# Generate a throwaway self-signed ECDSA P-256 cert into cert/key (the only
# server key shape both sides of our TLS stack support), via a direct argv
# vector -- no shell, so there is nothing here for a path to escape out of.
# Mirrors the old tools/openssl_interop_test.sh's
#   openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 \
#     -keyout key.pem -out cert.pem -days 2 -nodes -subj "/CN=localhost"
# Returns 1 on success, 0 on failure (prints a clear message via osl_fail
# either way -- unlike the shell version, which redirected openssl req's
# own stderr to /dev/null and relied on `set -e` to die silently).
int osl_generate_cert(char* openssl_bin, char* cert, char* key, char* curve):
	char** argv = strv_new(20)
	strv_set(argv, 0, c"openssl")
	strv_set(argv, 1, c"req")
	strv_set(argv, 2, c"-x509")
	strv_set(argv, 3, c"-newkey")
	strv_set(argv, 4, c"ec")
	strv_set(argv, 5, c"-pkeyopt")
	strv_set(argv, 6, curve)
	strv_set(argv, 7, c"-keyout")
	strv_set(argv, 8, key)
	strv_set(argv, 9, c"-out")
	strv_set(argv, 10, cert)
	strv_set(argv, 11, c"-days")
	strv_set(argv, 12, c"2")
	strv_set(argv, 13, c"-nodes")
	strv_set(argv, 14, c"-subj")
	strv_set(argv, 15, c"/CN=localhost")
	strv_set(argv, 16, c"-addext")
	strv_set(argv, 17, c"subjectAltName=DNS:localhost")
	strv_set(argv, 18, c"-addext")
	strv_set(argv, 19, c"basicConstraints=critical,CA:TRUE")

	process_result* pr = process_run(openssl_bin, argv, 0, 0, 30000)
	free(cast(void*, argv))
	if (pr == 0): return osl_fail(0, c"cert generation: spawn failed", 0)
	if (pr.status != 0):
		char* detail = 0
		if (pr.stderr_length > 0): detail = pr.stderr_text
		int r = osl_fail(0, c"cert generation failed", detail)
		process_result_free(pr)
		return r
	process_result_free(pr)
	return 1


int main():
	char* openssl_bin = process_which(c"openssl")
	if (openssl_bin == 0):
		test_skip(c"openssl interop OK (SKIP: no openssl on PATH)")
		return 0

	string_builder* dirb = string_new()
	string_append(dirb, c"bin/openssl_tls_interop_test_")
	string_append_int(dirb, getpid())
	char* dir = dirb.data
	free(dirb)

	# Best-effort cleanup from a previous failed run.
	dir_remove_all(dir)
	if (mkdir(dir, 493) != 0):
		print2(c"cannot create scratch dir: ")
		println2(dir)
		free(openssl_bin)
		return 1

	char* cert = path_join(dir, c"cert.pem")
	char* key = path_join(dir, c"key.pem")

	int ok = osl_generate_cert(openssl_bin, cert, key, c"ec_paramgen_curve:P-256")
	for suite_index in range(3):
		int suite = TLS_SUITE_CHACHA20_POLY1305_SHA256
		char* suite_name = c"TLS_CHACHA20_POLY1305_SHA256"
		if (suite_index == 1):
			suite = TLS_SUITE_AES_128_GCM_SHA256
			suite_name = c"TLS_AES_128_GCM_SHA256"
		if (suite_index == 2):
			suite = TLS_SUITE_AES_256_GCM_SHA384
			suite_name = c"TLS_AES_256_GCM_SHA384"
		for mode in range(3):
			if (ok != 0): ok = osl_client_direction(openssl_bin, cert, key, suite, suite_name, mode)
			if (ok != 0): ok = osl_server_direction(openssl_bin, cert, key, suite, suite_name, mode)
			if (ok != 0): ok = osl_resumption_direction(openssl_bin, cert, key, suite, suite_name, mode)

	# P-384 exercises both X.509 signatures and TLS CertificateVerify.
	if (ok != 0): ok = osl_generate_cert(openssl_bin, cert, key, c"ec_paramgen_curve:P-384")
	if (ok != 0): ok = osl_client_direction(openssl_bin, cert, key, TLS_SUITE_AES_256_GCM_SHA384, c"TLS_AES_256_GCM_SHA384", 2)

	free(cert)
	free(key)
	dir_remove_all(dir)
	free(dir)
	free(openssl_bin)

	if (ok == 0): return 1
	print(c"openssl interop OK\x0a")
	return 0
