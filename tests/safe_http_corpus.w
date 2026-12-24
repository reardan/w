# What clients send on a connection, with what a reader of HTTP/1.1
# requests must make of each, read by
# tests/safe_http_server_runtime_fixture.w (compiled under --safe) and
# tests/safe_http_server_diff_test.w (the differential against
# libs/standard/web/http_server.w). Scalar signatures only, so checked
# and unchecked code can import it; the unsafe: blocks hold the string
# literals, which are raw pointers.
#
# The inputs were written at authoring time by a script, one for each
# rule of the reader: request lines in every accepted and refused
# shape, header fields with their trimming, repeats, NUL bytes and
# control bytes, the framing rules (Host, Content-Length,
# Transfer-Encoding and their combinations), chunked bodies with
# extensions, trailers and every way a chunk can be malformed, requests
# that follow one another on a connection, and streams that end at
# every kind of place. Inputs that need thousands of bytes (the limits
# on lines, header blocks and bodies) are built by the tests instead.
#
# An expected result is the canonical text of the stream
# (tests/safe_http_request_text.w) as libs/standard/web/http_server.w
# produced it before its reader was shared with checked code (commit
# e5d7767), given as its length and a digest: h = (h * 31 + byte) &
# 0xffffff over the bytes, from 0.


int http_corpus_count():
	return 119


# The first http_corpus_valid() inputs are read to their end without an
# error; each of the rest ends in a request that fails.
int http_corpus_valid():
	return 42


# How many requests input `which` gives, the failed one included.
int http_corpus_requests(int which):
	int count = 0
	unsafe:
		char* counts = c"11111111123111111111121111111111111111211011111111111111111111111111111111111111111111111111111111111111111111111112211"
		count = counts[which] - '0'
	return count


# The request_*_error() code the last request of input `which` fails
# with, 0 when none fails.
int http_corpus_error(int which):
	int code = 0
	unsafe:
		char* codes = c"00000000000000000000000000000000000000000022222222222222222222222222266666222222222222222222555555552555522222222222222"
		code = codes[which] - '0'
	if (code != 0): code = code + 100
	return code


# The length of the canonical text of input `which`.
int http_corpus_length(int which):
	if (which == 0): return 58
	if (which == 1): return 170
	if (which == 2): return 138
	if (which == 3): return 116
	if (which == 4): return 42
	if (which == 5): return 70
	if (which == 6): return 66
	if (which == 7): return 80
	if (which == 8): return 72
	if (which == 9): return 162
	if (which == 10): return 234
	if (which == 11): return 62
	if (which == 12): return 120
	if (which == 13): return 92
	if (which == 14): return 117
	if (which == 15): return 99
	if (which == 16): return 91
	if (which == 17): return 74
	if (which == 18): return 107
	if (which == 19): return 67
	if (which == 20): return 80
	if (which == 21): return 155
	if (which == 22): return 91
	if (which == 23): return 136
	if (which == 24): return 92
	if (which == 25): return 87
	if (which == 26): return 96
	if (which == 27): return 95
	if (which == 28): return 94
	if (which == 29): return 93
	if (which == 30): return 70
	if (which == 31): return 64
	if (which == 32): return 86
	if (which == 33): return 94
	if (which == 34): return 94
	if (which == 35): return 85
	if (which == 36): return 78
	if (which == 37): return 70
	if (which == 38): return 193
	if (which == 39): return 349
	if (which == 40): return 356
	if (which == 41): return 3
	if (which == 42): return 22
	if (which == 43): return 22
	if (which == 44): return 23
	if (which == 45): return 23
	if (which == 46): return 23
	if (which == 47): return 23
	if (which == 48): return 23
	if (which == 49): return 23
	if (which == 50): return 23
	if (which == 51): return 23
	if (which == 52): return 23
	if (which == 53): return 23
	if (which == 54): return 23
	if (which == 55): return 23
	if (which == 56): return 23
	if (which == 57): return 23
	if (which == 58): return 54
	if (which == 59): return 54
	if (which == 60): return 67
	if (which == 61): return 54
	if (which == 62): return 54
	if (which == 63): return 54
	if (which == 64): return 54
	if (which == 65): return 54
	if (which == 66): return 47
	if (which == 67): return 108
	if (which == 68): return 105
	if (which == 69): return 83
	if (which == 70): return 93
	if (which == 71): return 96
	if (which == 72): return 79
	if (which == 73): return 87
	if (which == 74): return 76
	if (which == 75): return 79
	if (which == 76): return 78
	if (which == 77): return 78
	if (which == 78): return 79
	if (which == 79): return 79
	if (which == 80): return 80
	if (which == 81): return 80
	if (which == 82): return 87
	if (which == 83): return 97
	if (which == 84): return 87
	if (which == 85): return 87
	if (which == 86): return 87
	if (which == 87): return 87
	if (which == 88): return 87
	if (which == 89): return 87
	if (which == 90): return 78
	if (which == 91): return 83
	if (which == 92): return 86
	if (which == 93): return 86
	if (which == 94): return 86
	if (which == 95): return 86
	if (which == 96): return 86
	if (which == 97): return 86
	if (which == 98): return 86
	if (which == 99): return 86
	if (which == 100): return 86
	if (which == 101): return 86
	if (which == 102): return 86
	if (which == 103): return 86
	if (which == 104): return 86
	if (which == 105): return 86
	if (which == 106): return 86
	if (which == 107): return 86
	if (which == 108): return 86
	if (which == 109): return 86
	if (which == 110): return 22
	if (which == 111): return 32
	if (which == 112): return 32
	if (which == 113): return 54
	if (which == 114): return 22
	if (which == 115): return 81
	if (which == 116): return 96
	if (which == 117): return 23
	if (which == 118): return 23
	return 0


# The digest of the canonical text of input `which`.
int http_corpus_digest(int which):
	if (which == 0): return 5316458
	if (which == 1): return 6756915
	if (which == 2): return 3661196
	if (which == 3): return 16135642
	if (which == 4): return 3646902
	if (which == 5): return 15478605
	if (which == 6): return 7976157
	if (which == 7): return 9867834
	if (which == 8): return 6341754
	if (which == 9): return 12934625
	if (which == 10): return 4294224
	if (which == 11): return 851130
	if (which == 12): return 12020416
	if (which == 13): return 11271226
	if (which == 14): return 4022060
	if (which == 15): return 12102307
	if (which == 16): return 442348
	if (which == 17): return 7612799
	if (which == 18): return 5325881
	if (which == 19): return 12453990
	if (which == 20): return 2707964
	if (which == 21): return 2608145
	if (which == 22): return 12733044
	if (which == 23): return 16113349
	if (which == 24): return 4372888
	if (which == 25): return 9026325
	if (which == 26): return 9063182
	if (which == 27): return 376315
	if (which == 28): return 1688499
	if (which == 29): return 14480656
	if (which == 30): return 11344236
	if (which == 31): return 4219244
	if (which == 32): return 10717561
	if (which == 33): return 14485248
	if (which == 34): return 3581015
	if (which == 35): return 15489656
	if (which == 36): return 3521949
	if (which == 37): return 7472822
	if (which == 38): return 7426276
	if (which == 39): return 14881022
	if (which == 40): return 12606361
	if (which == 41): return 65999
	if (which == 42): return 9470476
	if (which == 43): return 9470631
	if (which == 44): return 8369077
	if (which == 45): return 8369077
	if (which == 46): return 8369077
	if (which == 47): return 8369108
	if (which == 48): return 8369108
	if (which == 49): return 8369108
	if (which == 50): return 8369077
	if (which == 51): return 8369108
	if (which == 52): return 8369015
	if (which == 53): return 8369139
	if (which == 54): return 8369170
	if (which == 55): return 8369170
	if (which == 56): return 8369108
	if (which == 57): return 8369170
	if (which == 58): return 12581411
	if (which == 59): return 12581411
	if (which == 60): return 1055101
	if (which == 61): return 12581225
	if (which == 62): return 12581163
	if (which == 63): return 12581256
	if (which == 64): return 12581256
	if (which == 65): return 12581225
	if (which == 66): return 9207920
	if (which == 67): return 11590844
	if (which == 68): return 10689140
	if (which == 69): return 2138995
	if (which == 70): return 1415443
	if (which == 71): return 13880384
	if (which == 72): return 16689123
	if (which == 73): return 15901153
	if (which == 74): return 8833574
	if (which == 75): return 5048799
	if (which == 76): return 6641569
	if (which == 77): return 4617627
	if (which == 78): return 16226359
	if (which == 79): return 732980
	if (which == 80): return 8669151
	if (which == 81): return 3208062
	if (which == 82): return 16400669
	if (which == 83): return 10737343
	if (which == 84): return 12267756
	if (which == 85): return 7248082
	if (which == 86): return 5960473
	if (which == 87): return 12257470
	if (which == 88): return 8114271
	if (which == 89): return 5085348
	if (which == 90): return 6017068
	if (which == 91): return 1121628
	if (which == 92): return 3799092
	if (which == 93): return 3799805
	if (which == 94): return 3799805
	if (which == 95): return 3799805
	if (which == 96): return 3799836
	if (which == 97): return 3799836
	if (which == 98): return 3799929
	if (which == 99): return 3800890
	if (which == 100): return 13005365
	if (which == 101): return 3799960
	if (which == 102): return 3799991
	if (which == 103): return 3799929
	if (which == 104): return 3799960
	if (which == 105): return 13004404
	if (which == 106): return 13004435
	if (which == 107): return 13004280
	if (which == 108): return 13004497
	if (which == 109): return 13005334
	if (which == 110): return 9470662
	if (which == 111): return 5065748
	if (which == 112): return 5066678
	if (which == 113): return 12580357
	if (which == 114): return 9470445
	if (which == 115): return 15653483
	if (which == 116): return 4325022
	if (which == 117): return 8369108
	if (which == 118): return 8369914
	return 0


int http_corpus_hex_digit(int c):
	if (c >= 'a'): return c - 'a' + 10
	return c - '0'


# Byte `index` of input `which`, or -1 at and past its end.
int http_corpus_byte(int which, int index):
	int value = 0 - 1
	unsafe:
		char* hex = c""
		int size = 0
		# 0: a GET
		if which == 0:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 37
		# 1: a query and several fields
		if which == 1:
			hex = c"474554202f7365617263683f713d772b6c616e6726706167653d3220485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a557365722d4167656e743a2070726f62652f312e300d0a4163636570743a202a2f2a0d0a4163636570742d4c616e67756167653a20656e0d0a0d0a"
			size = 116
		# 2: a body by Content-Length
		if which == 2:
			hex = c"504f5354202f7375626d697420485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d547970653a20746578742f706c61696e0d0a436f6e74656e742d4c656e6774683a2031310d0a0d0a68656c6c6f20776f726c64"
			size = 101
		# 3: a chunked body with extensions and trailers
		if which == 3:
			hex = c"504f5354202f75706c6f616420485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a353b6e616d653d76616c75650d0a68656c6c6f0d0a360d0a20776f726c640d0a300d0a582d547261696c65723a206f6e650d0a582d4f746865723a2074776f0d0a0d0a"
			size = 139
		# 4: HTTP/1.0 without Host
		if which == 4:
			hex = c"474554202f6f6c6420485454502f312e300d0a0d0a"
			size = 21
		# 5: HTTP/1.0 with keep-alive
		if which == 5:
			hex = c"474554202f6f6c6420485454502f312e300d0a436f6e6e656374696f6e3a206b6565702d616c6976650d0a0d0a"
			size = 45
		# 6: HTTP/1.0 with another Connection value
		if which == 6:
			hex = c"474554202f6f6c6420485454502f312e300d0a436f6e6e656374696f6e3a20757067726164650d0a0d0a"
			size = 42
		# 7: Connection: close
		if which == 7:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e6e656374696f6e3a20636c6f73650d0a0d0a"
			size = 56
		# 8: bare line feeds
		if which == 8:
			hex = c"474554202f6c6620485454502f312e310a486f73743a206578616d706c652e636f6d0a582d413a20310a0a"
			size = 43
		# 9: two requests in one read
		if which == 9:
			hex = c"474554202f666972737420485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a504f5354202f7365636f6e6420485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20330d0a0d0a616263"
			size = 108
		# 10: three requests, the middle one chunked
		if which == 10:
			hex = c"474554202f3120485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a505554202f3220485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a330d0a78797a0d0a300d0a0d0a44454c455445202f3320485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e6e656374696f6e3a20636c6f73650d0a0d0a"
			size = 177
		# 11: asterisk form
		if which == 11:
			hex = c"4f5054494f4e53202a20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 41
		# 12: absolute form
		if which == 12:
			hex = c"47455420687474703a2f2f6578616d706c652e636f6d3a383038302f612f623f633d6420485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 67
		# 13: authority form
		if which == 13:
			hex = c"434f4e4e454354206578616d706c652e636f6d3a34343320485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 55
		# 14: values trimmed of spaces and tabs
		if which == 14:
			hex = c"474554202f20485454502f312e310d0a486f73743a6578616d706c652e636f6d0d0a582d5061646465643a2009202076616c7565207769746820207370616365732009200d0a582d456d7074793a0d0a582d426c616e6b3a2020200d0a0d0a"
			size = 95
		# 15: a field repeated
		if which == 15:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a4163636570743a20746578742f68746d6c0d0a4143434550543a20746578742f706c61696e0d0a6163636570743a0d0a4163636570743a202a2f2a0d0a0d0a"
			size = 98
		# 16: every token character in a name
		if which == 16:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a2123242526272a2b2d2e5e5f607c7e3039617a415a3a20746f6b656e0d0a0d0a"
			size = 67
		# 17: a method of token characters
		if which == 17:
			hex = c"4d2d534541524348217e202f7373647020485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 48
		# 18: high bytes and marks in the target
		if which == 18:
			hex = c"474554202f636166c3a92fff803f783d3f793d31267a3dfe236672616720485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 61
		# 19: an empty query
		if which == 19:
			hex = c"474554202f706174683f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 42
		# 20: a query on a target that is not origin form
		if which == 20:
			hex = c"474554206578616d706c653f783d3120485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 47
		# 21: Content-Length: 0 and a next request
		if which == 21:
			hex = c"504f5354202f656d70747920485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a474554202f6e65787420485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 103
		# 22: Content-Length with leading zeros
		if which == 22:
			hex = c"504f5354202f7a20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20303030350d0a0d0a3132333435"
			size = 66
		# 23: chunked in capitals, sizes in capitals
		if which == 23:
			hex = c"504f5354202f6320485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a20204348554e4b4544200d0a0d0a410d0a303132333435363738390d0a314620093b6578740d0a797979797979797979797979797979797979797979797979797979797979790d0a300d0a0d0a"
			size = 132
		# 24: a chunked body with no data
		if which == 24:
			hex = c"504f5354202f6320485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a300d0a0d0a"
			size = 72
		# 25: chunks ended by bare line feeds
		if which == 25:
			hex = c"504f5354202f6320485454502f312e310a486f73743a20680a5472616e736665722d456e636f64696e673a206368756e6b65640a0a340a7778797a0a320a61620a300a543a20310a0a"
			size = 73
		# 26: zeros before a chunk size
		if which == 26:
			hex = c"504f5354202f6320485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3030303030340d0a7778797a0d0a30300d0a0d0a"
			size = 87
		# 27: Connection with several elements
		if which == 27:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e6e656374696f6e3a204b6565702d416c6976652c20557067726164650d0a0d0a"
			size = 70
		# 28: close among several Connection fields
		if which == 28:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e6e656374696f6e3a20757067726164650d0a436f6e6e656374696f6e3a20666f6f3b434c4f53450d0a0d0a"
			size = 81
		# 29: a word that only contains close
		if which == 29:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e6e656374696f6e3a20636c6f7365642c206e6f742d636c6f73650d0a0d0a"
			size = 68
		# 30: HTTP/1.0 with keep-alive and close
		if which == 30:
			hex = c"474554202f20485454502f312e300d0a436f6e6e656374696f6e3a20636c6f7365096b6565702d616c6976650d0a0d0a"
			size = 48
		# 31: a NUL byte ends the request line
		if which == 31:
			hex = c"474554202f6e756c20485454502f312e310020616e64206d6f72650d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 50
		# 32: a NUL byte ends a value
		if which == 32:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a582d4375743a206b657074200064726f7070656420200d0a582d476f6e653a2000616c6c0d0a0d0a"
			size = 75
		# 33: a NUL byte after chunked
		if which == 33:
			hex = c"504f5354202f6320485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65642000677a69700d0a0d0a310d0a7a0d0a300d0a0d0a"
			size = 84
		# 34: a NUL byte ends a chunk size
		if which == 34:
			hex = c"504f5354202f6320485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a32007a7a0d0a68690d0a30000d0a0d0a"
			size = 83
		# 35: a NUL byte ends a Content-Length
		if which == 35:
			hex = c"504f5354202f6320485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a203200390d0a0d0a6f6b"
			size = 62
		# 36: control bytes inside a value
		if which == 36:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a582d5261773a20610d6201637f64ff650d0a0d0a"
			size = 55
		# 37: a carriage return alone before the line feed pair
		if which == 37:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a582d43523a20760d0d0a0d0a"
			size = 47
		# 38: a body that holds a request
		if which == 38:
			hex = c"504f5354202f7772617020485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a2033370d0a0d0a474554202f696e6e657220485454502f312e310d0a486f73743a20696e6e65720d0a0d0a474554202f616674657220485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 140
		# 39: a body of every byte value
		if which == 39:
			hex = c"504f5354202f62696e20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a203235360d0a0d0a000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"
			size = 318
		# 40: chunked data of every byte value
		if which == 40:
			hex = c"504f5354202f62696e20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a38300d0a000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f0d0a38300d0a808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff0d0a300d0a0d0a"
			size = 342
		# 41: no bytes at all
		# 42: an empty line first
		if which == 42:
			hex = c"0d0a474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 39
		# 43: no version
		if which == 43:
			hex = c"474554202f0d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 28
		# 44: a version in small letters
		if which == 44:
			hex = c"474554202f20687474702f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 37
		# 45: HTTP/2.0
		if which == 45:
			hex = c"474554202f20485454502f322e300d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 37
		# 46: HTTP/1.2
		if which == 46:
			hex = c"474554202f20485454502f312e320d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 37
		# 47: bytes after the version
		if which == 47:
			hex = c"474554202f20485454502f312e31200d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 38
		# 48: two spaces after the method
		if which == 48:
			hex = c"47455420202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 38
		# 49: two spaces after the target
		if which == 49:
			hex = c"474554202f2020485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 38
		# 50: a tab between the parts
		if which == 50:
			hex = c"474554092f09485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 37
		# 51: a space first
		if which == 51:
			hex = c"20474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 38
		# 52: no target
		if which == 52:
			hex = c"47455420485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 35
		# 53: a method that is no token
		if which == 53:
			hex = c"4728452954202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 39
		# 54: a control byte in the target
		if which == 54:
			hex = c"474554202f61016220485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 40
		# 55: DEL in the target
		if which == 55:
			hex = c"474554202f617f6220485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 40
		# 56: a NUL byte in the method
		if which == 56:
			hex = c"47450054202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 38
		# 57: a NUL byte in the target
		if which == 57:
			hex = c"474554202f61006220485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a"
			size = 40
		# 58: a field without a colon
		if which == 58:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a4e6f436f6c6f6e486572650d0a0d0a"
			size = 50
		# 59: a space before the colon
		if which == 59:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a582d5370616365203a20760d0a0d0a"
			size = 50
		# 60: a folded line
		if which == 60:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a582d466f6c643a20610d0a20620d0a0d0a"
			size = 52
		# 61: a line that starts with a tab
		if which == 61:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a09583a20610d0a0d0a"
			size = 44
		# 62: an empty name
		if which == 62:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a3a20760d0a0d0a"
			size = 42
		# 63: a name that is no token
		if which == 63:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5820593a20760d0a0d0a"
			size = 45
		# 64: a NUL byte in a name
		if which == 64:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5800593a20760d0a0d0a"
			size = 45
		# 65: a high byte in a name
		if which == 65:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a58e93a20760d0a0d0a"
			size = 44
		# 66: HTTP/1.1 without Host
		if which == 66:
			hex = c"474554202f20485454502f312e310d0a4163636570743a202a2f2a0d0a0d0a"
			size = 31
		# 67: Transfer-Encoding and Content-Length
		if which == 67:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a436f6e74656e742d4c656e6774683a20350d0a0d0a350d0a68656c6c6f0d0a300d0a0d0a"
			size = 100
		# 68: Content-Length and Transfer-Encoding: gzip
		if which == 68:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20350d0a5472616e736665722d456e636f64696e673a20677a69700d0a0d0a68656c6c6f"
			size = 87
		# 69: Transfer-Encoding: gzip
		if which == 69:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a20677a69700d0a0d0a68656c6c6f"
			size = 68
		# 70: Transfer-Encoding: gzip, chunked
		if which == 70:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a20677a69702c206368756e6b65640d0a0d0a300d0a0d0a"
			size = 77
		# 71: Transfer-Encoding twice
		if which == 71:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a300d0a0d0a"
			size = 99
		# 72: Transfer-Encoding empty
		if which == 72:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a0d0a0d0a"
			size = 58
		# 73: Transfer-Encoding: chunkedx
		if which == 73:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b6564780d0a0d0a"
			size = 67
		# 74: Content-Length empty
		if which == 74:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a0d0a0d0a"
			size = 55
		# 75: Content-Length in letters
		if which == 75:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a206162630d0a0d0a"
			size = 59
		# 76: Content-Length negative
		if which == 76:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a202d310d0a0d0a"
			size = 58
		# 77: Content-Length with a sign
		if which == 77:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a202b350d0a0d0a68656c6c6f"
			size = 63
		# 78: Content-Length of two numbers
		if which == 78:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a203520350d0a0d0a68656c6c6f"
			size = 64
		# 79: Content-Length in hex
		if which == 79:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a203078350d0a0d0a68656c6c6f"
			size = 64
		# 80: Content-Length twice, the same
		if which == 80:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20350d0a436f6e74656e742d4c656e6774683a20350d0a0d0a68656c6c6f"
			size = 81
		# 81: Content-Length twice, different
		if which == 81:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20350d0a436f6e74656e742d4c656e6774683a20360d0a0d0a68656c6c6f21"
			size = 82
		# 82: Content-Length one over the cap
		if which == 82:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20313037333734313832350d0a0d0a"
			size = 66
		# 83: Content-Length of twenty digits
		if which == 83:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a2039393939393939393939393939393939393939390d0a0d0a"
			size = 76
		# 84: Content-Length 4294967301
		if which == 84:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20343239343936373330310d0a0d0a68656c6c6f"
			size = 71
		# 85: Content-Length 2147483648
		if which == 85:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20323134373438333634380d0a0d0a68656c6c6f"
			size = 71
		# 86: a gigabyte announced and nothing sent
		if which == 86:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20313033333734313832350d0a0d0a"
			size = 66
		# 87: a little more announced
		if which == 87:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20313037323734313832350d0a0d0a"
			size = 66
		# 88: a little less announced
		if which == 88:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20313037313734313832350d0a0d0a"
			size = 66
		# 89: the cap announced
		if which == 89:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20313037333734313832340d0a0d0a68656c6c6f"
			size = 71
		# 90: a body cut short
		if which == 90:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a2031300d0a0d0a68656c6c6f"
			size = 63
		# 91: megabytes announced, five bytes sent
		if which == 91:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a436f6e74656e742d4c656e6774683a20383338383630380d0a0d0a68656c6c6f"
			size = 68
		# 92: a chunk size that is empty
		if which == 92:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a0d0a68656c6c6f0d0a300d0a0d0a"
			size = 80
		# 93: a chunk size in other letters
		if which == 93:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a7a7a0d0a68656c6c6f0d0a300d0a0d0a"
			size = 82
		# 94: a chunk size that is negative
		if which == 94:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a2d310d0a68656c6c6f0d0a300d0a0d0a"
			size = 82
		# 95: a space before a chunk size
		if which == 95:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a20350d0a68656c6c6f0d0a300d0a0d0a"
			size = 82
		# 96: a letter after a chunk size
		if which == 96:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3520780d0a68656c6c6f0d0a300d0a0d0a"
			size = 83
		# 97: a chunk size with 0x
		if which == 97:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3078350d0a68656c6c6f0d0a300d0a0d0a"
			size = 83
		# 98: a chunk one over the cap
		if which == 98:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3830303030310d0a68656c6c6f0d0a300d0a0d0a"
			size = 86
		# 99: a chunk size of sixteen digits
		if which == 99:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a666666666666666666666666666666660d0a68656c6c6f0d0a300d0a0d0a"
			size = 96
		# 100: a chunk of the cap, cut short
		if which == 100:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3830303030300d0a68656c6c6f0d0a300d0a0d0a"
			size = 86
		# 101: a byte where a chunk should end
		if which == 101:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f580d0a300d0a0d0a"
			size = 82
		# 102: a carriage return and a byte where a chunk should end
		if which == 102:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d580a300d0a0d0a"
			size = 82
		# 103: the end where a chunk should end
		if which == 103:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f"
			size = 74
		# 104: the end after a chunk's carriage return
		if which == 104:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d"
			size = 75
		# 105: the end before a chunk size
		if which == 105:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d0a"
			size = 76
		# 106: the end in a chunk size
		if which == 106:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d0a31"
			size = 77
		# 107: the end in a chunk
		if which == 107:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c"
			size = 72
		# 108: the end before the trailers end
		if which == 108:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d0a300d0a"
			size = 79
		# 109: the end in a trailer
		if which == 109:
			hex = c"504f5354202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d0a300d0a582d543a2076"
			size = 85
		# 110: the end in the request line
		if which == 110:
			hex = c"474554202f204854"
			size = 8
		# 111: the end after the request line
		if which == 111:
			hex = c"474554202f20485454502f312e310d0a"
			size = 16
		# 112: the end in a header line
		if which == 112:
			hex = c"474554202f20485454502f312e310d0a486f73743a20657861"
			size = 25
		# 113: the end before the blank line
		if which == 113:
			hex = c"474554202f20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a"
			size = 35
		# 114: a carriage return and no more
		if which == 114:
			hex = c"0d"
			size = 1
		# 115: a good request, then a bad one
		if which == 115:
			hex = c"474554202f6f6b20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a4241440d0a0d0a"
			size = 46
		# 116: a good request, then half of one
		if which == 116:
			hex = c"474554202f6f6b20485454502f312e310d0a486f73743a206578616d706c652e636f6d0d0a0d0a474554202f63757420485454502f312e310d0a486f"
			size = 60
		# 117: a response where a request should be
		if which == 117:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 38
		# 118: a TLS hello
		if which == 118:
			hex = c"16030100c8010000c40303000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b"
			size = 71
		if (index >= 0 && index < size): value = http_corpus_hex_digit(hex[index * 2]) * 16 + http_corpus_hex_digit(hex[index * 2 + 1])
	return value
