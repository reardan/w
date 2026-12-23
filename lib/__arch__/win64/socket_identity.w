# Peer identity over Winsock. There are no peer credentials: the caller
# sees IO_UNSUPPORTED for those (-ENOSYS).
import lib.__arch__.sockets


int socket_identity_supported():
	return 1


int socket_identity_getpeername(int fd, char* addr, int32* length):
	int result = ws_result(ws_getpeername(fd, cast(int, addr), cast(int, length)))
	if (result == 0): ws_address_out(cast(int, addr))
	return result


int socket_identity_shutdown(int fd, int direction):
	return ws_result(ws_shutdown(fd, direction))


int socket_identity_credentials(int fd, int* pid, int* uid, int* gid):
	return -38
