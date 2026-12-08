# wbuild: binary=wpack arch=x64 input=tools/wpack.w input=tools/wpack_lib.w output=bin/wpack
# wbuild: step="bin/wv2 tools/wpack.w -o bin/wpack"
/*
wpack: the stage-1 executable-packer CLI (reardan/w#802).

  wpack pack   <input> <output>    compress <input> into a WPK1 container
  wpack unpack <input> <output>    validate a WPK1 container, restore the
                                   byte-identical original
  wpack verify <a> <b>             exit 0 iff <a> and <b> are byte-identical
                                   (a shell-free cmp for the round-trip gate)

Packing is lossless and the container is fully validated on unpack
(magic, header CRC, method, bounds, payload CRC, inner Adler-32, size),
so a round-trip reproduces the input exactly and any corruption is
rejected with a message. It is NOT yet a self-extracting executable --
that loader stub is stage 2 (docs/projects/executable_packer.md). The
container logic lives in tools/wpack_lib.w so the test reuses it.
*/
import lib.lib
import lib.stream
import tools.wpack_lib
import libs.extras.compress.deflate


void wpack_usage():
	wstream* err = stderr_writer()
	stream_write_line(err, c"usage: wpack pack|unpack|verify <a> <b>")
	stream_flush(err)


# msg already carries any "wpack: " prefix it needs (the wpack_error_string
# messages do); printed verbatim so it is never doubled.
void wpack_die(char* msg):
	wstream* err = stderr_writer()
	stream_write_line(err, msg)
	stream_flush(err)


int wpack_do_pack(char* in_path, char* out_path):
	wpack_blob* src = wpack_read_file(in_path)
	if (src == 0):
		wpack_die(c"wpack: cannot read input file")
		return 1
	wpack_blob* packed = wpack_pack(src.data, src.length, DEFLATE_LEVEL_BEST())
	wpack_blob_free(src)
	int ok = wpack_write_file(out_path, packed.data, packed.length)
	wpack_blob_free(packed)
	if (ok == 0):
		wpack_die(c"wpack: cannot write output file")
		return 1
	return 0


int wpack_do_unpack(char* in_path, char* out_path):
	wpack_blob* src = wpack_read_file(in_path)
	if (src == 0):
		wpack_die(c"wpack: cannot read input file")
		return 1
	wresult[wpack_blob*]* r = wpack_unpack(src.data, src.length)
	wpack_blob_free(src)
	if (result_is_error[wpack_blob*](r)):
		int code = result_code[wpack_blob*](r)
		result_free[wpack_blob*](r)
		wpack_die(wpack_error_string(code))
		return 1
	wpack_blob* out = result_value[wpack_blob*](r)
	result_free[wpack_blob*](r)
	int ok = wpack_write_file(out_path, out.data, out.length)
	wpack_blob_free(out)
	if (ok == 0):
		wpack_die(c"wpack: cannot write output file")
		return 1
	return 0


# Byte-identical compare of two files, used by the round-trip test gate so
# it needs no external cmp (wbuild steps run with no shell).
int wpack_do_verify(char* a_path, char* b_path):
	wpack_blob* a = wpack_read_file(a_path)
	if (a == 0):
		wpack_die(c"wpack: cannot read first file")
		return 1
	wpack_blob* b = wpack_read_file(b_path)
	if (b == 0):
		wpack_blob_free(a)
		wpack_die(c"wpack: cannot read second file")
		return 1
	int same = a.length == b.length
	if (same):
		for i in range(a.length):
			if (a.data[i] != b.data[i]):
				same = 0
				break
	wpack_blob_free(a)
	wpack_blob_free(b)
	if (same == 0):
		wpack_die(c"wpack: files differ")
		return 1
	return 0


int main(int argc, int argv):
	if (argc != 4):
		wpack_usage()
		return 1
	char** cmd_slot = argv + __word_size__
	char* cmd = *cmd_slot
	char** in_slot = argv + 2 * __word_size__
	char* in_path = *in_slot
	char** out_slot = argv + 3 * __word_size__
	char* out_path = *out_slot
	if (strcmp(cmd, c"pack") == 0): return wpack_do_pack(in_path, out_path)
	if (strcmp(cmd, c"unpack") == 0): return wpack_do_unpack(in_path, out_path)
	if (strcmp(cmd, c"verify") == 0): return wpack_do_verify(in_path, out_path)
	wpack_usage()
	return 1
