# The JSON documents tests/safe_json_runtime_fixture.w (compiled under
# --safe) and tests/safe_json_scan_test.w (the differential against
# json_parse) both read. Scalar signatures only, so checked and unchecked
# code can import it; the one unsafe: block holds the string literals,
# which are raw pointers.


int json_corpus_count():
	return 74


# Byte `index` of document `which`, or 0 at and past its end.
int json_corpus_char(int which, int index):
	int c = 0
	unsafe:
		char* text = c""
		if which == 0: text = c"null"
		if which == 1: text = c"true"
		if which == 2: text = c"false"
		if which == 3: text = c"nul"
		if which == 4: text = c"truE"
		if which == 5: text = c"falsey"
		if which == 6: text = c"0"
		if which == 7: text = c"-0"
		if which == 8: text = c"7"
		if which == 9: text = c"-12345"
		if which == 10: text = c"01"
		if which == 11: text = c"-"
		if which == 12: text = c"+1"
		if which == 13: text = c"2147483647"
		if which == 14: text = c"-2147483648"
		if which == 15: text = c"99999999999999999999999999"
		if which == 16: text = c"-99999999999999999999999999"
		if which == 17: text = c"1.5"
		if which == 18: text = c"1."
		if which == 19: text = c".5"
		if which == 20: text = c"1e5"
		if which == 21: text = c"1E+5"
		if which == 22: text = c"1e-"
		if which == 23: text = c"1e"
		if which == 24: text = c"-0.0e0"
		if which == 25: text = c"1.2.3"
		if which == 26: text = c"\x22\x22"
		if which == 27: text = c"\x22abc\x22"
		if which == 28: text = c"\x22abc"
		if which == 29: text = c"\x22a\x5c\x22b\x22"
		if which == 30: text = c"\x22\x5c\x5c\x5c/\x5cb\x5cf\x5cn\x5cr\x5ct\x22"
		if which == 31: text = c"\x22\x5cq\x22"
		if which == 32: text = c"\x22\x5c"
		if which == 33: text = c"\x22\x5cu0041\x5cu00e9\x5cu20ac\x22"
		if which == 34: text = c"\x22\x5cud83d\x5cude00\x22"
		if which == 35: text = c"\x22\x5cud83d\x22"
		if which == 36: text = c"\x22\x5cude00x\x22"
		if which == 37: text = c"\x22\x5cud83d\x5cu0041\x22"
		if which == 38: text = c"\x22\x5cud83d\x5cn\x22"
		if which == 39: text = c"\x22\x5cu12g4\x22"
		if which == 40: text = c"\x22\x5cu12"
		if which == 41: text = c"\x22\x5cud83d\x5cu"
		if which == 42: text = c"\x22\xc3\xa9\xe2\x82\xac\x22"
		if which == 43: text = c"\x22tab\x09inside\x22"
		if which == 44: text = c"[]"
		if which == 45: text = c"[ ]"
		if which == 46: text = c"[1,2,3]"
		if which == 47: text = c"[1,2,]"
		if which == 48: text = c"[1 2]"
		if which == 49: text = c"["
		if which == 50: text = c"[1"
		if which == 51: text = c"]"
		if which == 52: text = c"[[],[[]],{}]"
		if which == 53: text = c"{}"
		if which == 54: text = c"{ }"
		if which == 55: text = c"{\x22a\x22:1}"
		if which == 56: text = c"{\x22a\x22 : 1 , \x22b\x22 : [true,null] }"
		if which == 57: text = c"{\x22a\x22:1,}"
		if which == 58: text = c"{\x22a\x22 1}"
		if which == 59: text = c"{a:1}"
		if which == 60: text = c"{\x22a\x22:}"
		if which == 61: text = c"{\x22a\x22:1"
		if which == 62: text = c"{\x22a\x22"
		if which == 63: text = c"{\x22a\x22:1,\x22a\x22:2,\x22b\x22:{\x22c\x22:[10,\x22x\x22,{\x22d\x22:-4}]}}"
		if which == 64: text = c" \x09\x0a\x0d [ 1 , \x22two\x22 , 3.0 , false ] \x0a"
		if which == 65: text = c"1 2"
		if which == 66: text = c"{} x"
		if which == 67: text = c""
		if which == 68: text = c"   "
		if which == 69: text = c"[[[[1]]]]"
		if which == 70: text = c"{\x22k\x22:{\x22k\x22:{\x22k\x22:{\x22k\x22:0}}}}"
		if which == 71: text = c"[[[[[1]]]]]"
		if which == 72: text = c"\x22\x5cu0000\x22"
		if which == 73: text = c"[\x22a\x22,\x22\x5cu00DF\x22,-7,12]"
		int i = 0
		while ((i < index) && (text[i] != 0)): i = i + 1
		c = text[i] & 255
	return c


# 1 when document `which` is valid JSON under the default nesting limit.
int json_corpus_valid(int which):
	int valid = 0
	unsafe:
		char* flags = c"11100011110001111100110010110110011111100011111000001111100000011000011111"
		valid = flags[which] - '0'
	return valid
