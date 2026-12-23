# GetModuleFileNameW(NULL): the full path of this process's executable,
# with forward slashes (lib.path splits on those; Windows accepts both).
import lib.lib

c_lib "kernel32.dll"
extern int GetModuleFileNameW(int module, char* buffer, int size)


char* self_exe_path():
	# 32768 UTF-16 units is the longest extended-length path.
	char* wide = cast(char*, malloc(65536 + 2))
	int n = GetModuleFileNameW(0, wide, 32768)
	if ((n <= 0) || (n >= 32768)):
		free(wide)
		return 0
	wide[n * 2] = 0
	wide[n * 2 + 1] = 0
	# win_utf8 returns fresh pages (win_wide_free); callers free() the path.
	char* pages = win_utf8(wide)
	free(wide)
	if (pages == 0): return 0
	char* path = strclone(pages)
	win_wide_free(pages)
	int i = 0
	while (path[i] != 0):
		if (path[i] == '\\'): path[i] = '/'
		i = i + 1
	return path
