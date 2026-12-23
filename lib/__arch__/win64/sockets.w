# Winsock backend for lib/net.w, imported through the per-target
# socket_abi module. The rest of lib/ speaks the Linux socket ABI: small
# integer descriptors that close, poll, fcntl, read and write accept,
# Linux constants, and negated Linux errno results. This module
# translates at that boundary.
#
# A socket is a kernel handle, so its value doubles as the descriptor.
# Open ones are recorded in a table, which is how the hooks in
# lib/__arch__/win64/syscalls.w tell sockets from files. Programs that
# never import lib/net.w do not link ws2_32.
#
# AF_UNIX streams need Windows 10 1803 or later (no peer uid/gid, no
# socketpair). sys_socketpair is a connected loopback TCP pair.
import lib.__arch__.syscalls
import lib.memory

c_lib "ws2_32.dll"
extern int ws_startup(int version, char* data) = "WSAStartup"
extern int ws_last_error() = "WSAGetLastError"
extern int ws_socket(int family, int kind, int protocol, int info, int group, int flags) = "WSASocketW"
extern int ws_bind(int s, int addr, int length) = "bind"
extern int ws_listen(int s, int backlog) = "listen"
extern int ws_accept(int s, int addr, int length) = "accept"
extern int ws_connect(int s, int addr, int length) = "connect"
extern int ws_recv(int s, int buf, int length, int flags) = "recv"
extern int ws_send(int s, int buf, int length, int flags) = "send"
extern int ws_recvfrom(int s, int buf, int length, int flags, int addr, int addr_length) = "recvfrom"
extern int ws_sendto(int s, int buf, int length, int flags, int addr, int addr_length) = "sendto"
extern int ws_getsockname(int s, int addr, int length) = "getsockname"
extern int ws_getpeername(int s, int addr, int length) = "getpeername"
extern int ws_getsockopt(int s, int level, int name, int value, int length) = "getsockopt"
extern int ws_setsockopt(int s, int level, int name, int value, int length) = "setsockopt"
extern int ws_select(int count, int readable, int writable, int failed, int timeout) = "select"
extern int ws_ioctl(int s, int command, int argument) = "ioctlsocket"
extern int ws_shutdown(int s, int how) = "shutdown"
extern int ws_close(int s) = "closesocket"


const int ws_af_unix = 1
const int ws_af_inet6_linux = 10
const int ws_af_inet6 = 23
const int ws_sockaddr_max = 128


# One open socket: the state Winsock cannot report back.
struct ws_entry:
	int handle
	int nonblocking
	int timed        # SO_RCVTIMEO is set: an expired recv is -EAGAIN


int ws_started
ws_entry* ws_table
int ws_count
int ws_capacity


ws_entry* ws_find(int fd):
	for i in range(ws_count):
		if (ws_table[i].handle == fd): return &ws_table[i]
	return 0


# Linux errno for a Winsock error code, negated.
int ws_errno(int code):
	if (code == 10004): return -4
	if (code == 10009): return -9
	if (code == 10013): return -13
	if (code == 10014): return -14
	if (code == 10022): return -22
	if (code == 10024): return -24
	if (code == 10035): return -11
	if (code == 10036): return -115
	if (code == 10037): return -114
	if (code == 10038): return -88
	# WSAEDESTADDRREQ..WSAEADDRNOTAVAIL run in the order of Linux 89..99.
	if ((code >= 10039) && (code <= 10049)): return 10039 - 89 - code
	if (code == 10050): return -100
	if (code == 10051): return -101
	if (code == 10052): return -102
	if (code == 10053): return -103
	if (code == 10054): return -104
	if (code == 10055): return -105
	if (code == 10056): return -106
	if (code == 10057): return -107
	if (code == 10058): return -32
	if (code == 10060): return -110
	if (code == 10061): return -111
	if (code == 10064): return -112
	if (code == 10065): return -113
	return -5


int ws_fail():
	return ws_errno(cast(int32, ws_last_error()))


int ws_result(int rc):
	if (cast(int32, rc) < 0): return ws_fail()
	return cast(int32, rc)


int ws_hook_close(int fd, int unused_a, int unused_b):
	ws_entry* entry = ws_find(fd)
	if (entry == 0): return win_not_socket
	ws_count = ws_count - 1
	ws_entry* last = &ws_table[ws_count]
	entry.handle = last.handle
	entry.nonblocking = last.nonblocking
	entry.timed = last.timed
	return ws_result(ws_close(fd))


# F_GETFL (3) and F_SETFL (4) carry O_NONBLOCK; F_SETFD (2) has nothing
# to do, because no socket here is inheritable.
int ws_hook_fcntl(int fd, int command, int argument):
	ws_entry* entry = ws_find(fd)
	if (entry == 0): return win_not_socket
	if (command == 2): return 0
	if (command == 1): return 1
	if (command == 3):
		if (entry.nonblocking): return 2 + 2048
		return 2
	if (command != 4): return -22
	int32 enabled = 0
	if (argument & 2048): enabled = 1
	int result = ws_result(ws_ioctl(fd, cast(int, 0x8004667e), cast(int, &enabled))) /* FIONBIO */
	if (result == 0): entry.nonblocking = enabled
	return result


# poll(2) events of one socket through a zero-timeout select. The except
# set is how Winsock reports a failed nonblocking connect.
int ws_hook_ready(int fd, int events, int unused):
	if (ws_find(fd) == 0): return win_not_socket
	# fd_set: a 32-bit count padded to 8, then the sockets.
	int[2] readable
	int[2] writable
	int[2] failed
	int[2] timeout
	timeout[0] = 0
	timeout[1] = 0
	readable[0] = (events & 1) != 0
	writable[0] = (events & 4) != 0
	failed[0] = 1
	readable[1] = fd
	writable[1] = fd
	failed[1] = fd
	int rc = cast(int32, ws_select(0, cast(int, &readable[0]), cast(int, &writable[0]), cast(int, &failed[0]), cast(int, &timeout[0])))
	if (rc < 0): return 32
	if (rc == 0): return 0
	int revents = 0
	if (load_int32(cast(char*, &readable[0]))): revents = revents | 1
	if (load_int32(cast(char*, &writable[0]))): revents = revents | 4
	if (load_int32(cast(char*, &failed[0]))): revents = revents | 8 | (events & 4)
	return revents


int ws_recv_result(int fd, int rc):
	int result = ws_result(rc)
	if (result == -110):
		ws_entry* entry = ws_find(fd)
		if ((entry != 0) && entry.timed): return -11
	return result


int ws_hook_read(int fd, int buf, int length):
	if (ws_find(fd) == 0): return win_not_socket
	return ws_recv_result(fd, ws_recv(fd, buf, length, 0))


int ws_hook_write(int fd, int buf, int length):
	if (ws_find(fd) == 0): return win_not_socket
	return ws_result(ws_send(fd, buf, length, 0))


int ws_begin():
	if (ws_started): return 0
	char[512] data /* WSADATA is 408 bytes */
	int rc = cast(int32, ws_startup(514, &data[0]))
	if (rc != 0): return ws_errno(rc)
	ws_started = 1
	win_socket_close = ws_hook_close
	win_socket_fcntl = ws_hook_fcntl
	win_socket_ready = ws_hook_ready
	win_socket_read = ws_hook_read
	win_socket_write = ws_hook_write
	return 0


# Records a socket handle, or maps the failure of the call that made it.
int ws_adopt(int handle):
	if (handle == -1): return ws_fail()
	if (ws_count == ws_capacity):
		int grown = ws_capacity * 2 + 8
		ws_entry* table = cast(ws_entry*, malloc(grown * sizeof(ws_entry)))
		for i in range(ws_count):
			table[i].handle = ws_table[i].handle
			table[i].nonblocking = ws_table[i].nonblocking
			table[i].timed = ws_table[i].timed
		if (ws_table != 0): free(ws_table)
		ws_table = table
		ws_capacity = grown
	ws_entry* entry = &ws_table[ws_count]
	entry.handle = handle
	entry.nonblocking = 0
	entry.timed = 0
	ws_count = ws_count + 1
	SetHandleInformation(handle, 1, 0)
	return handle


# Copies a Linux sockaddr into out with the Windows family number, and
# backslashes in a Unix path. Returns the length to pass, or -22.
int ws_address_in(int addr, int length, char* out):
	if ((addr == 0) || (length < 2) || (length > ws_sockaddr_max)): return -22
	char* source = cast(char*, addr)
	for i in range(ws_sockaddr_max): out[i] = 0
	for i in range(length): out[i] = source[i]
	int family = load_int16(source) & 65535
	if (family == ws_af_inet6_linux): save_int16(out, ws_af_inet6)
	if (family == ws_af_unix):
		if (length > 110): return -22
		for i in range(length):
			if ((i >= 2) && (out[i] == '/')): out[i] = 92
		# Winsock wants the whole structure.
		return 110
	return length


void ws_address_out(int addr):
	if (addr == 0): return
	char* p = cast(char*, addr)
	if ((load_int16(p) & 65535) == ws_af_inet6): save_int16(p, ws_af_inet6_linux)


int sys_socket(int family, int socket_type, int protocol):
	int err = ws_begin()
	if (err < 0): return err
	if (family == ws_af_inet6_linux): family = ws_af_inet6
	# WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT
	int fd = ws_adopt(ws_socket(family, socket_type & 15, protocol, 0, 0, 129))
	if ((fd >= 0) && (socket_type & 2048)): ws_hook_fcntl(fd, 4, 2048)
	return fd


int sys_bind(int fd, int addr, int length):
	char[128] native
	int size = ws_address_in(addr, length, &native[0])
	if (size < 0): return size
	return ws_result(ws_bind(fd, cast(int, &native[0]), size))


int sys_listen(int fd, int backlog):
	return ws_result(ws_listen(fd, backlog))


int sys_accept(int fd, int addr, int length):
	int accepted = ws_adopt(ws_accept(fd, addr, length))
	if (accepted < 0): return accepted
	ws_address_out(addr)
	# Winsock hands the listener's nonblocking mode on; Linux does not.
	ws_hook_fcntl(accepted, 4, 0)
	return accepted


int sys_connect(int fd, int addr, int length):
	char[128] native
	int size = ws_address_in(addr, length, &native[0])
	if (size < 0): return size
	int result = ws_result(ws_connect(fd, cast(int, &native[0]), size))
	if (result == -11): return -115
	return result


int sys_getsockname(int fd, int addr, int length):
	int result = ws_result(ws_getsockname(fd, addr, length))
	if (result == 0): ws_address_out(addr)
	return result


int ws_native_level(int level):
	if (level == 1): return 65535
	return level


# The Winsock number of a Linux socket option, -1 when there is none.
int ws_native_option(int level, int name):
	if (level == 41):
		if (name == 26): return 27 /* IPV6_V6ONLY */
		return name
	if (level != 1): return name
	if (name == 4): return 4103  /* SO_ERROR */
	if (name == 6): return 32    /* SO_BROADCAST */
	if (name == 7): return 4097  /* SO_SNDBUF */
	if (name == 8): return 4098  /* SO_RCVBUF */
	if (name == 9): return 8     /* SO_KEEPALIVE */
	if (name == 13): return 128  /* SO_LINGER */
	if (name == 20): return 4102 /* SO_RCVTIMEO */
	if (name == 21): return 4101 /* SO_SNDTIMEO */
	return -1


int sys_setsockopt(int fd, int level, int name, int value, int length):
	# What SO_REUSEADDR grants on Linux (binding over TIME_WAIT) is the
	# default here; Winsock's option of that name lets two live listeners
	# share a port.
	if ((level == 1) && (name == 2)): return 0
	int option = ws_native_option(level, name)
	if (option < 0): return -92
	if ((level == 1) && ((name == 20) || (name == 21))):
		# struct timeval to 32-bit milliseconds.
		if (length < 16): return -22
		int32 ms = load_int64(cast(char*, value)) * 1000 + (load_int64(cast(char*, value + 8)) + 999) / 1000
		ws_entry* entry = ws_find(fd)
		if ((entry != 0) && (name == 20)): entry.timed = ms != 0
		return ws_result(ws_setsockopt(fd, 65535, option, cast(int, &ms), 4))
	return ws_result(ws_setsockopt(fd, ws_native_level(level), option, value, length))


int sys_getsockopt(int fd, int level, int name, int value, int length):
	int option = ws_native_option(level, name)
	if (option < 0): return -92
	int result = ws_result(ws_getsockopt(fd, ws_native_level(level), option, value, length))
	if ((result == 0) && (level == 1) && (name == 4)):
		char* p = cast(char*, value)
		int code = load_int32(p)
		if (code != 0): save_int32(p, 0 - ws_errno(code))
	return result


# MSG_NOSIGNAL and MSG_DONTWAIT have no Winsock counterpart: there is no
# SIGPIPE, and nonblocking is a property of the socket.
int ws_native_flags(int flags):
	return flags & 7


int sys_sendto(int fd, char* buf, int length, int flags, int addr, int addr_length):
	if (addr == 0): return ws_result(ws_send(fd, cast(int, buf), length, ws_native_flags(flags)))
	char[128] native
	int size = ws_address_in(addr, addr_length, &native[0])
	if (size < 0): return size
	return ws_result(ws_sendto(fd, cast(int, buf), length, ws_native_flags(flags), cast(int, &native[0]), size))


int sys_recvfrom(int fd, char* buf, int length, int flags, int addr, int addr_length):
	int result = ws_recv_result(fd, ws_recvfrom(fd, cast(int, buf), length, ws_native_flags(flags), addr, addr_length))
	if (result >= 0): ws_address_out(addr)
	return result


int sys_recv(int fd, char* buf, int length, int flags):
	return ws_recv_result(fd, ws_recv(fd, cast(int, buf), length, ws_native_flags(flags)))


# A connected pair over loopback TCP. The accepted end is only trusted
# when it comes from the port the other end is bound to, so another local
# process cannot slip in between.
int sys_socketpair(int family, int socket_type, int protocol, int fds):
	if ((socket_type & 15) != 1): return -94
	int listener = sys_socket(2, 1, 0)
	if (listener < 0): return listener
	int client = -1
	int server = -1
	char[16] addr
	char[16] peer
	int32 length = 16
	for i in range(16): addr[i] = 0
	addr[0] = 2
	addr[4] = 127
	addr[7] = 1
	int err = sys_bind(listener, cast(int, &addr[0]), 16)
	if (err == 0): err = sys_listen(listener, 1)
	if (err == 0): err = sys_getsockname(listener, cast(int, &addr[0]), cast(int, &length))
	if (err == 0):
		client = sys_socket(2, 1, 0)
		if (client < 0): err = client
	if (err == 0): err = sys_connect(client, cast(int, &addr[0]), 16)
	if (err == 0): err = sys_getsockname(client, cast(int, &addr[0]), cast(int, &length))
	while ((err == 0) && (server < 0)):
		length = 16
		server = sys_accept(listener, cast(int, &peer[0]), cast(int, &length))
		if (server < 0): err = server
		else if ((peer[2] != addr[2]) || (peer[3] != addr[3])):
			close(server)
			server = -1
	close(listener)
	if (err < 0):
		if (client >= 0): close(client)
		return err
	int32 enabled = 1
	ws_setsockopt(client, 6, 1, cast(int, &enabled), 4) /* TCP_NODELAY */
	ws_setsockopt(server, 6, 1, cast(int, &enabled), 4)
	save_int32(cast(char*, fds), client)
	save_int32(cast(char*, fds + 4), server)
	return 0
