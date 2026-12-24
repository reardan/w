# What servers send on a connection, with what a reader of HTTP/1.1
# responses must make of each, read by
# tests/safe_http_client_runtime_fixture.w (compiled under --safe) and
# tests/safe_http_client_diff_test.w (the differential against
# libs/standard/web/http_client.w). Scalar signatures only, so checked
# and unchecked code can import it; the unsafe: blocks hold the string
# literals, which are raw pointers.
#
# The inputs were written at authoring time by a script, one for each
# rule of the reader: status lines in every accepted and refused shape,
# interim responses, header fields with their trimming, repeats,
# Set-Cookie lines, NUL bytes and control bytes, the framing rules
# (HEAD, 204 and 304, Transfer-Encoding before Content-Length, a body
# to the end of the connection), chunked bodies with extensions,
# trailers and every way a chunk can be malformed, redirects with and
# without a Location, and streams that end at every kind of place.
# Inputs that need thousands of bytes (the limits on lines, header
# blocks and bodies) are built by the tests instead.
#
# An expected result is the canonical text of the response
# (tests/safe_http_response_text.w) as libs/standard/web/http_client.w
# produced it before its reader was shared with checked code (commit
# e5d7767), given as its length and a digest: h = (h * 31 + byte) &
# 0xffffff over the bytes, from 0.


int http_response_corpus_count():
	return 150


# The first http_response_corpus_valid() inputs are a response read to
# its end without an error (one of them is no bytes at all); each of
# the rest fails.
int http_response_corpus_valid():
	return 68


int http_response_corpus_digit(int c):
	if (c >= 'a'): return c - 'a' + 10
	return c - '0'


# The response_*_error() code input `which` fails with as the answer to
# a GET, 0 when it does not fail.
int http_response_corpus_error(int which):
	int code = 0
	unsafe:
		char* codes = c"00000000000000000000000000000000000000000000000000000000000000000000888888888888888888888888888888888888888888888888cccbbbbbbbbcbbbbbcccccc88888888888"
		code = http_response_corpus_digit(codes[which])
	return code


# The same as the answer to a HEAD, which has no body.
int http_response_corpus_head_error(int which):
	int code = 0
	unsafe:
		char* codes = c"000000000000000000000000000000000000000000000000000000000000000000008888888888888888888888888888800000000000000000000000000000000000000000088888888888"
		code = http_response_corpus_digit(codes[which])
	return code


# The status of input `which`, 0 when its header block never ends.
int http_response_corpus_status(int which):
	if (which == 0): return 200
	if (which == 1): return 200
	if (which == 2): return 200
	if (which == 3): return 200
	if (which == 4): return 200
	if (which == 5): return 200
	if (which == 6): return 404
	if (which == 7): return 200
	if (which == 8): return 200
	if (which == 9): return 200
	if (which == 10): return 200
	if (which == 11): return 200
	if (which == 12): return 200
	if (which == 13): return 200
	if (which == 14): return 200
	if (which == 15): return 200
	if (which == 16): return 204
	if (which == 17): return 304
	if (which == 18): return 204
	if (which == 19): return 200
	if (which == 20): return 200
	if (which == 21): return 200
	if (which == 22): return 200
	if (which == 23): return 200
	if (which == 24): return 200
	if (which == 25): return 200
	if (which == 26): return 200
	if (which == 27): return 200
	if (which == 28): return 200
	if (which == 29): return 200
	if (which == 30): return 200
	if (which == 31): return 200
	if (which == 32): return 200
	if (which == 33): return 200
	if (which == 34): return 200
	if (which == 35): return 200
	if (which == 36): return 302
	if (which == 37): return 301
	if (which == 38): return 303
	if (which == 39): return 307
	if (which == 40): return 308
	if (which == 41): return 302
	if (which == 42): return 302
	if (which == 43): return 302
	if (which == 44): return 300
	if (which == 45): return 302
	if (which == 46): return 200
	if (which == 47): return 200
	if (which == 48): return 200
	if (which == 49): return 200
	if (which == 50): return 200
	if (which == 51): return 200
	if (which == 52): return 200
	if (which == 53): return 200
	if (which == 54): return 200
	if (which == 55): return 200
	if (which == 56): return 200
	if (which == 57): return 200
	if (which == 58): return 200
	if (which == 59): return 200
	if (which == 60): return 200
	if (which == 61): return 200
	if (which == 62): return 200
	if (which == 63): return 200
	if (which == 64): return 200
	if (which == 65): return 999
	if (which == 66): return 200
	if (which == 97): return 200
	if (which == 98): return 200
	if (which == 99): return 200
	if (which == 100): return 200
	if (which == 101): return 200
	if (which == 102): return 200
	if (which == 103): return 200
	if (which == 104): return 200
	if (which == 105): return 200
	if (which == 106): return 200
	if (which == 107): return 200
	if (which == 108): return 200
	if (which == 109): return 200
	if (which == 110): return 200
	if (which == 111): return 200
	if (which == 112): return 200
	if (which == 113): return 200
	if (which == 114): return 200
	if (which == 115): return 200
	if (which == 116): return 200
	if (which == 117): return 200
	if (which == 118): return 200
	if (which == 119): return 200
	if (which == 120): return 200
	if (which == 121): return 200
	if (which == 122): return 200
	if (which == 123): return 200
	if (which == 124): return 200
	if (which == 125): return 200
	if (which == 126): return 200
	if (which == 127): return 200
	if (which == 128): return 200
	if (which == 129): return 200
	if (which == 130): return 200
	if (which == 131): return 200
	if (which == 132): return 200
	if (which == 133): return 200
	if (which == 134): return 200
	if (which == 135): return 200
	if (which == 136): return 200
	if (which == 137): return 200
	if (which == 138): return 200
	return 0


# How many bytes of input `which` its response takes as the answer to
# a GET: the reader must not touch a byte past them.
int http_response_corpus_consumed(int which):
	if (which == 0): return 76
	if (which == 1): return 161
	if (which == 2): return 104
	if (which == 3): return 80
	if (which == 4): return 37
	if (which == 5): return 38
	if (which == 6): return 56
	if (which == 7): return 40
	if (which == 8): return 64
	if (which == 9): return 57
	if (which == 10): return 40
	if (which == 11): return 59
	if (which == 12): return 71
	if (which == 13): return 82
	if (which == 14): return 69
	if (which == 15): return 45
	if (which == 16): return 46
	if (which == 17): return 68
	if (which == 18): return 51
	if (which == 19): return 38
	if (which == 20): return 38
	if (which == 21): return 46
	if (which == 22): return 43
	if (which == 23): return 80
	if (which == 24): return 82
	if (which == 25): return 112
	if (which == 26): return 52
	if (which == 27): return 64
	if (which == 28): return 67
	if (which == 29): return 59
	if (which == 30): return 79
	if (which == 31): return 65
	if (which == 32): return 121
	if (which == 33): return 91
	if (which == 34): return 140
	if (which == 35): return 96
	if (which == 36): return 62
	if (which == 37): return 97
	if (which == 38): return 62
	if (which == 39): return 106
	if (which == 40): return 70
	if (which == 41): return 41
	if (which == 42): return 69
	if (which == 43): return 52
	if (which == 44): return 66
	if (which == 45): return 61
	if (which == 46): return 97
	if (which == 47): return 82
	if (which == 48): return 134
	if (which == 49): return 73
	if (which == 50): return 68
	if (which == 51): return 47
	if (which == 52): return 41
	if (which == 53): return 76
	if (which == 54): return 65
	if (which == 55): return 64
	if (which == 56): return 63
	if (which == 57): return 42
	if (which == 58): return 56
	if (which == 59): return 42
	if (which == 60): return 48
	if (which == 61): return 296
	if (which == 62): return 320
	if (which == 63): return 77
	if (which == 64): return 34
	if (which == 65): return 43
	if (which == 66): return 39
	if (which == 67): return 0
	if (which == 68): return 2
	if (which == 69): return 16
	if (which == 70): return 17
	if (which == 71): return 15
	if (which == 72): return 17
	if (which == 73): return 17
	if (which == 74): return 18
	if (which == 75): return 18
	if (which == 76): return 17
	if (which == 77): return 16
	if (which == 78): return 18
	if (which == 79): return 16
	if (which == 80): return 18
	if (which == 81): return 17
	if (which == 82): return 17
	if (which == 83): return 10
	if (which == 84): return 11
	if (which == 85): return 18
	if (which == 86): return 18
	if (which == 87): return 18
	if (which == 88): return 30
	if (which == 89): return 30
	if (which == 90): return 32
	if (which == 91): return 24
	if (which == 92): return 22
	if (which == 93): return 25
	if (which == 94): return 25
	if (which == 95): return 24
	if (which == 96): return 59
	if (which == 97): return 44
	if (which == 98): return 53
	if (which == 99): return 75
	if (which == 100): return 39
	if (which == 101): return 67
	if (which == 102): return 48
	if (which == 103): return 67
	if (which == 104): return 36
	if (which == 105): return 40
	if (which == 106): return 39
	if (which == 107): return 39
	if (which == 108): return 40
	if (which == 109): return 40
	if (which == 110): return 57
	if (which == 111): return 57
	if (which == 112): return 47
	if (which == 113): return 57
	if (which == 114): return 47
	if (which == 115): return 47
	if (which == 116): return 47
	if (which == 117): return 44
	if (which == 118): return 49
	if (which == 119): return 49
	if (which == 120): return 51
	if (which == 121): return 51
	if (which == 122): return 51
	if (which == 123): return 52
	if (which == 124): return 52
	if (which == 125): return 55
	if (which == 126): return 65
	if (which == 127): return 67
	if (which == 128): return 62
	if (which == 129): return 56
	if (which == 130): return 57
	if (which == 131): return 55
	if (which == 132): return 56
	if (which == 133): return 57
	if (which == 134): return 47
	if (which == 135): return 58
	if (which == 136): return 53
	if (which == 137): return 60
	if (which == 138): return 66
	if (which == 139): return 10
	if (which == 140): return 17
	if (which == 141): return 27
	if (which == 142): return 36
	if (which == 143): return 1
	if (which == 144): return 25
	if (which == 145): return 29
	if (which == 146): return 36
	if (which == 147): return 125
	if (which == 148): return 31
	if (which == 149): return 22
	return 0


# The length of the canonical text of input `which`.
int http_response_corpus_length(int which):
	if (which == 0): return 85
	if (which == 1): return 177
	if (which == 2): return 63
	if (which == 3): return 86
	if (which == 4): return 44
	if (which == 5): return 44
	if (which == 6): return 46
	if (which == 7): return 44
	if (which == 8): return 72
	if (which == 9): return 63
	if (which == 10): return 44
	if (which == 11): return 66
	if (which == 12): return 79
	if (which == 13): return 78
	if (which == 14): return 77
	if (which == 15): return 55
	if (which == 16): return 42
	if (which == 17): return 64
	if (which == 18): return 47
	if (which == 19): return 42
	if (which == 20): return 42
	if (which == 21): return 50
	if (which == 22): return 47
	if (which == 23): return 77
	if (which == 24): return 79
	if (which == 25): return 93
	if (which == 26): return 51
	if (which == 27): return 57
	if (which == 28): return 55
	if (which == 29): return 53
	if (which == 30): return 53
	if (which == 31): return 44
	if (which == 32): return 44
	if (which == 33): return 44
	if (which == 34): return 44
	if (which == 35): return 44
	if (which == 36): return 65
	if (which == 37): return 89
	if (which == 38): return 61
	if (which == 39): return 87
	if (which == 40): return 60
	if (which == 41): return 42
	if (which == 42): return 62
	if (which == 43): return 56
	if (which == 44): return 58
	if (which == 45): return 64
	if (which == 46): return 101
	if (which == 47): return 72
	if (which == 48): return 181
	if (which == 49): return 82
	if (which == 50): return 75
	if (which == 51): return 44
	if (which == 52): return 44
	if (which == 53): return 70
	if (which == 54): return 68
	if (which == 55): return 53
	if (which == 56): return 53
	if (which == 57): return 44
	if (which == 58): return 62
	if (which == 59): return 42
	if (which == 60): return 54
	if (which == 61): return 302
	if (which == 62): return 309
	if (which == 63): return 82
	if (which == 64): return 36
	if (which == 65): return 42
	if (which == 66): return 20
	if (which == 67): return 1
	if (which == 68): return 16
	if (which == 69): return 16
	if (which == 70): return 16
	if (which == 71): return 16
	if (which == 72): return 16
	if (which == 73): return 16
	if (which == 74): return 16
	if (which == 75): return 16
	if (which == 76): return 16
	if (which == 77): return 16
	if (which == 78): return 16
	if (which == 79): return 16
	if (which == 80): return 16
	if (which == 81): return 16
	if (which == 82): return 16
	if (which == 83): return 16
	if (which == 84): return 16
	if (which == 85): return 16
	if (which == 86): return 16
	if (which == 87): return 16
	if (which == 88): return 16
	if (which == 89): return 16
	if (which == 90): return 29
	if (which == 91): return 16
	if (which == 92): return 16
	if (which == 93): return 16
	if (which == 94): return 16
	if (which == 95): return 16
	if (which == 96): return 62
	if (which == 97): return 48
	if (which == 98): return 58
	if (which == 99): return 61
	if (which == 100): return 44
	if (which == 101): return 53
	if (which == 102): return 52
	if (which == 103): return 74
	if (which == 104): return 41
	if (which == 105): return 44
	if (which == 106): return 43
	if (which == 107): return 43
	if (which == 108): return 44
	if (which == 109): return 44
	if (which == 110): return 45
	if (which == 111): return 45
	if (which == 112): return 52
	if (which == 113): return 62
	if (which == 114): return 52
	if (which == 115): return 52
	if (which == 116): return 53
	if (which == 117): return 49
	if (which == 118): return 54
	if (which == 119): return 52
	if (which == 120): return 52
	if (which == 121): return 52
	if (which == 122): return 52
	if (which == 123): return 52
	if (which == 124): return 52
	if (which == 125): return 52
	if (which == 126): return 52
	if (which == 127): return 65
	if (which == 128): return 57
	if (which == 129): return 57
	if (which == 130): return 57
	if (which == 131): return 57
	if (which == 132): return 57
	if (which == 133): return 57
	if (which == 134): return 52
	if (which == 135): return 57
	if (which == 136): return 55
	if (which == 137): return 57
	if (which == 138): return 57
	if (which == 139): return 16
	if (which == 140): return 16
	if (which == 141): return 16
	if (which == 142): return 38
	if (which == 143): return 16
	if (which == 144): return 16
	if (which == 145): return 16
	if (which == 146): return 16
	if (which == 147): return 16
	if (which == 148): return 16
	if (which == 149): return 16
	return 0


# The digest of the canonical text of input `which`.
int http_response_corpus_digest(int which):
	if (which == 0): return 1872390
	if (which == 1): return 5272355
	if (which == 2): return 13842599
	if (which == 3): return 14070044
	if (which == 4): return 7962714
	if (which == 5): return 7962714
	if (which == 6): return 4531457
	if (which == 7): return 16380120
	if (which == 8): return 12471935
	if (which == 9): return 8730546
	if (which == 10): return 12065890
	if (which == 11): return 9945198
	if (which == 12): return 14728649
	if (which == 13): return 1230269
	if (which == 14): return 10637762
	if (which == 15): return 3893228
	if (which == 16): return 5592442
	if (which == 17): return 7944605
	if (which == 18): return 460459
	if (which == 19): return 957234
	if (which == 20): return 957234
	if (which == 21): return 3320592
	if (which == 22): return 11256874
	if (which == 23): return 4802568
	if (which == 24): return 4568600
	if (which == 25): return 11914650
	if (which == 26): return 8107587
	if (which == 27): return 6274566
	if (which == 28): return 15447621
	if (which == 29): return 8594084
	if (which == 30): return 8594084
	if (which == 31): return 7962714
	if (which == 32): return 7962714
	if (which == 33): return 7962714
	if (which == 34): return 7962714
	if (which == 35): return 7962714
	if (which == 36): return 2470751
	if (which == 37): return 15426386
	if (which == 38): return 10660572
	if (which == 39): return 2238841
	if (which == 40): return 16498590
	if (which == 41): return 6240629
	if (which == 42): return 16593980
	if (which == 43): return 16026217
	if (which == 44): return 7265783
	if (which == 45): return 10497303
	if (which == 46): return 13005876
	if (which == 47): return 11737349
	if (which == 48): return 433216
	if (which == 49): return 12178495
	if (which == 50): return 5189032
	if (which == 51): return 7962714
	if (which == 52): return 7962714
	if (which == 53): return 6915087
	if (which == 54): return 12629956
	if (which == 55): return 14362929
	if (which == 56): return 8594084
	if (which == 57): return 7962714
	if (which == 58): return 14677223
	if (which == 59): return 957234
	if (which == 60): return 11028776
	if (which == 61): return 14210362
	if (which == 62): return 2224742
	if (which == 63): return 13373265
	if (which == 64): return 13175721
	if (which == 65): return 14896921
	if (which == 66): return 1196946
	if (which == 67): return 67
	if (which == 68): return 10223008
	if (which == 69): return 10223008
	if (which == 70): return 10223008
	if (which == 71): return 10223008
	if (which == 72): return 10223008
	if (which == 73): return 10223008
	if (which == 74): return 10223008
	if (which == 75): return 10223008
	if (which == 76): return 10223008
	if (which == 77): return 10223008
	if (which == 78): return 10223008
	if (which == 79): return 10223008
	if (which == 80): return 10223008
	if (which == 81): return 10223008
	if (which == 82): return 10223008
	if (which == 83): return 10223008
	if (which == 84): return 10223008
	if (which == 85): return 10223008
	if (which == 86): return 10223008
	if (which == 87): return 10223008
	if (which == 88): return 10223008
	if (which == 89): return 10223008
	if (which == 90): return 16493729
	if (which == 91): return 10223008
	if (which == 92): return 10223008
	if (which == 93): return 10223008
	if (which == 94): return 10223008
	if (which == 95): return 10223008
	if (which == 96): return 16369157
	if (which == 97): return 6624891
	if (which == 98): return 4577021
	if (which == 99): return 6719962
	if (which == 100): return 12675493
	if (which == 101): return 4705452
	if (which == 102): return 13413577
	if (which == 103): return 2336001
	if (which == 104): return 13398569
	if (which == 105): return 1074988
	if (which == 106): return 7586507
	if (which == 107): return 4871697
	if (which == 108): return 14752724
	if (which == 109): return 15883639
	if (which == 110): return 7921425
	if (which == 111): return 6232658
	if (which == 112): return 16658578
	if (which == 113): return 238545
	if (which == 114): return 14491043
	if (which == 115): return 14360701
	if (which == 116): return 13869916
	if (which == 117): return 10557830
	if (which == 118): return 9307525
	if (which == 119): return 16580531
	if (which == 120): return 16580531
	if (which == 121): return 16580531
	if (which == 122): return 16580531
	if (which == 123): return 16580531
	if (which == 124): return 16580531
	if (which == 125): return 16580531
	if (which == 126): return 16580531
	if (which == 127): return 11031236
	if (which == 128): return 12897646
	if (which == 129): return 12897646
	if (which == 130): return 12897646
	if (which == 131): return 12897646
	if (which == 132): return 12897646
	if (which == 133): return 1647279
	if (which == 134): return 10921426
	if (which == 135): return 1647279
	if (which == 136): return 1158164
	if (which == 137): return 1647279
	if (which == 138): return 1647279
	if (which == 139): return 10223008
	if (which == 140): return 10223008
	if (which == 141): return 10223008
	if (which == 142): return 11396737
	if (which == 143): return 10223008
	if (which == 144): return 10223008
	if (which == 145): return 10223008
	if (which == 146): return 10223008
	if (which == 147): return 10223008
	if (which == 148): return 10223008
	if (which == 149): return 10223008
	return 0


# The digest of its canonical text as the answer to a HEAD.
int http_response_corpus_head_digest(int which):
	if (which == 0): return 9429571
	if (which == 1): return 554526
	if (which == 2): return 11619333
	if (which == 3): return 5459975
	if (which == 4): return 218547
	if (which == 5): return 218547
	if (which == 6): return 7407803
	if (which == 7): return 4312497
	if (which == 8): return 6390936
	if (which == 9): return 14319221
	if (which == 10): return 13194171
	if (which == 11): return 10350983
	if (which == 12): return 23850
	if (which == 13): return 12662332
	if (which == 14): return 3429731
	if (which == 15): return 15838246
	if (which == 16): return 5592442
	if (which == 17): return 7944605
	if (which == 18): return 460459
	if (which == 19): return 3596081
	if (which == 20): return 3596081
	if (which == 21): return 15379601
	if (which == 22): return 11929462
	if (which == 23): return 10723401
	if (which == 24): return 5792953
	if (which == 25): return 14446565
	if (which == 26): return 11619333
	if (which == 27): return 11619333
	if (which == 28): return 11619333
	if (which == 29): return 11619333
	if (which == 30): return 11619333
	if (which == 31): return 218547
	if (which == 32): return 218547
	if (which == 33): return 218547
	if (which == 34): return 218547
	if (which == 35): return 218547
	if (which == 36): return 15687808
	if (which == 37): return 9429549
	if (which == 38): return 13242493
	if (which == 39): return 11064054
	if (which == 40): return 7381469
	if (which == 41): return 8879476
	if (which == 42): return 12747451
	if (which == 43): return 8021032
	if (which == 44): return 15025142
	if (which == 45): return 4970454
	if (which == 46): return 10478805
	if (which == 47): return 2331844
	if (which == 48): return 13574881
	if (which == 49): return 11398462
	if (which == 50): return 2073993
	if (which == 51): return 218547
	if (which == 52): return 218547
	if (which == 53): return 15983502
	if (which == 54): return 715523
	if (which == 55): return 15698794
	if (which == 56): return 11619333
	if (which == 57): return 218547
	if (which == 58): return 10830694
	if (which == 59): return 3596081
	if (which == 60): return 493223
	if (which == 61): return 4128342
	if (which == 62): return 11619333
	if (which == 63): return 853427
	if (which == 64): return 11049552
	if (which == 65): return 758552
	if (which == 66): return 11049552
	if (which == 67): return 67
	if (which == 68): return 10223008
	if (which == 69): return 10223008
	if (which == 70): return 10223008
	if (which == 71): return 10223008
	if (which == 72): return 10223008
	if (which == 73): return 10223008
	if (which == 74): return 10223008
	if (which == 75): return 10223008
	if (which == 76): return 10223008
	if (which == 77): return 10223008
	if (which == 78): return 10223008
	if (which == 79): return 10223008
	if (which == 80): return 10223008
	if (which == 81): return 10223008
	if (which == 82): return 10223008
	if (which == 83): return 10223008
	if (which == 84): return 10223008
	if (which == 85): return 10223008
	if (which == 86): return 10223008
	if (which == 87): return 10223008
	if (which == 88): return 10223008
	if (which == 89): return 10223008
	if (which == 90): return 16493729
	if (which == 91): return 10223008
	if (which == 92): return 10223008
	if (which == 93): return 10223008
	if (which == 94): return 10223008
	if (which == 95): return 10223008
	if (which == 96): return 16369157
	if (which == 97): return 3913716
	if (which == 98): return 2078006
	if (which == 99): return 15848705
	if (which == 100): return 9285534
	if (which == 101): return 15216339
	if (which == 102): return 1305026
	if (which == 103): return 5501242
	if (which == 104): return 9017040
	if (which == 105): return 14462245
	if (which == 106): return 8018354
	if (which == 107): return 5303544
	if (which == 108): return 11362765
	if (which == 109): return 12493680
	if (which == 110): return 3495992
	if (which == 111): return 1807225
	if (which == 112): return 4550027
	if (which == 113): return 14794122
	if (which == 114): return 2382492
	if (which == 115): return 2252150
	if (which == 116): return 6238794
	if (which == 117): return 1626605
	if (which == 118): return 11340586
	if (which == 119): return 11619333
	if (which == 120): return 11619333
	if (which == 121): return 11619333
	if (which == 122): return 11619333
	if (which == 123): return 11619333
	if (which == 124): return 11619333
	if (which == 125): return 11619333
	if (which == 126): return 11619333
	if (which == 127): return 11619333
	if (which == 128): return 11619333
	if (which == 129): return 11619333
	if (which == 130): return 11619333
	if (which == 131): return 11619333
	if (which == 132): return 11619333
	if (which == 133): return 11619333
	if (which == 134): return 11619333
	if (which == 135): return 11619333
	if (which == 136): return 11619333
	if (which == 137): return 11619333
	if (which == 138): return 11619333
	if (which == 139): return 10223008
	if (which == 140): return 10223008
	if (which == 141): return 10223008
	if (which == 142): return 11396737
	if (which == 143): return 10223008
	if (which == 144): return 10223008
	if (which == 145): return 10223008
	if (which == 146): return 10223008
	if (which == 147): return 10223008
	if (which == 148): return 10223008
	if (which == 149): return 10223008
	return 0


# Byte `index` of input `which`, or -1 at and past its end.
int http_response_corpus_byte(int which, int index):
	int value = 0 - 1
	unsafe:
		char* hex = c""
		int size = 0
		# 0: a body by Content-Length
		if which == 0:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d547970653a20746578742f706c61696e0d0a436f6e74656e742d4c656e6774683a2031310d0a0d0a68656c6c6f20776f726c64"
			size = 76
		# 1: several fields
		if which == 1:
			hex = c"485454502f312e3120323030204f4b0d0a5365727665723a2070726f62652f312e300d0a446174653a204d6f6e2c203031204a616e20323032362030303a30303a303020474d540d0a436f6e74656e742d547970653a20746578742f68746d6c3b20636861727365743d7574662d380d0a43616368652d436f6e74726f6c3a206e6f2d63616368650d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 161
		# 2: a chunked body with extensions and trailers
		if which == 2:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a353b6e616d653d76616c75650d0a68656c6c6f0d0a360d0a20776f726c640d0a300d0a582d547261696c65723a20310d0a593a20320d0a0d0a"
			size = 104
		# 3: a body to the end of the connection
		if which == 3:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d547970653a20746578742f706c61696e0d0a0d0a616c6c206f6620746869732069732074686520626f64790d0a746f2074686520656e64"
			size = 80
		# 4: no reason phrase
		if which == 4:
			hex = c"485454502f312e31203230300d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 37
		# 5: an empty reason phrase
		if which == 5:
			hex = c"485454502f312e3120323030200d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 38
		# 6: a reason phrase of several words
		if which == 6:
			hex = c"485454502f312e3120343034204e6f7420466f756e6420417420416c6c0d0a436f6e74656e742d4c656e6774683a20340d0a0d0a676f6e65"
			size = 56
		# 7: HTTP/1.0 without keep-alive
		if which == 7:
			hex = c"485454502f312e3020323030204f4b0d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 40
		# 8: HTTP/1.0 with keep-alive
		if which == 8:
			hex = c"485454502f312e3020323030204f4b0d0a436f6e6e656374696f6e3a206b6565702d616c6976650d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 64
		# 9: HTTP/1.0 to the end of the connection
		if which == 9:
			hex = c"485454502f312e3020323030204f4b0d0a436f6e6e656374696f6e3a206b6565702d616c6976650d0a0d0a6f6c64207374796c6520626f6479"
			size = 57
		# 10: HTTP/1.9
		if which == 10:
			hex = c"485454502f312e3920323030204f4b0d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 40
		# 11: Connection: close
		if which == 11:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e6e656374696f6e3a20636c6f73650d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 59
		# 12: Connection with several elements
		if which == 12:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e6e656374696f6e3a204b6565702d416c6976652c20557067726164650d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 71
		# 13: close among several Connection fields
		if which == 13:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e6e656374696f6e3a20757067726164650d0a436f6e6e656374696f6e3a20666f6f3b434c4f53450d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 82
		# 14: a word that only contains close
		if which == 14:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e6e656374696f6e3a20636c6f7365642c206e6f742d636c6f73650d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 69
		# 15: bare line feeds
		if which == 15:
			hex = c"485454502f312e3120323030204f4b0a436f6e74656e742d4c656e6774683a20330a582d413a20310a0a616263"
			size = 45
		# 16: 204 with a Content-Length
		if which == 16:
			hex = c"485454502f312e3120323034204e6f20436f6e74656e740d0a436f6e74656e742d4c656e6774683a20350d0a0d0a68656c6c6f"
			size = 51
		# 17: 304 with Transfer-Encoding
		if which == 17:
			hex = c"485454502f312e3120333034204e6f74204d6f6469666965640d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a455461673a202278220d0a0d0a350d0a68656c6c6f0d0a300d0a0d0a"
			size = 83
		# 18: 204 with a Content-Length that is no number
		if which == 18:
			hex = c"485454502f312e3120323034204e6f20436f6e74656e740d0a436f6e74656e742d4c656e6774683a2062616e616e610d0a0d0a"
			size = 51
		# 19: Content-Length: 0
		if which == 19:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 38
		# 20: Content-Length: 0 and bytes after it
		if which == 20:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a485454502f312e3120353030204e6578740d0a0d0a"
			size = 59
		# 21: Content-Length with leading zeros
		if which == 21:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20303030350d0a0d0a3132333435"
			size = 46
		# 22: bytes after the body
		if which == 22:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20350d0a0d0a68656c6c6f485454502f312e3120343034204e6578740d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 83
		# 23: Transfer-Encoding before Content-Length
		if which == 23:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a436f6e74656e742d4c656e6774683a2039390d0a0d0a330d0a6162630d0a300d0a0d0a"
			size = 80
		# 24: Transfer-Encoding and a Content-Length that is no number
		if which == 24:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a206e696e650d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a330d0a6162630d0a300d0a0d0a"
			size = 82
		# 25: chunked in capitals, sizes in capitals
		if which == 25:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a20204348554e4b4544200d0a0d0a410d0a303132333435363738390d0a314620093b6578740d0a797979797979797979797979797979797979797979797979797979797979790d0a300d0a0d0a"
			size = 112
		# 26: a chunked body with no data
		if which == 26:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a300d0a0d0a"
			size = 52
		# 27: chunks ended by bare line feeds
		if which == 27:
			hex = c"485454502f312e3120323030204f4b0a5472616e736665722d456e636f64696e673a206368756e6b65640a0a340a7778797a0a320a61620a300a543a20310a0a"
			size = 64
		# 28: zeros before a chunk size
		if which == 28:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3030303030340d0a7778797a0d0a30300d0a0d0a"
			size = 67
		# 29: bytes after a chunked body
		if which == 29:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a320d0a68690d0a300d0a0d0a485454502f312e3120323030204f4b0d0a0d0a"
			size = 78
		# 30: a trailer that is no header field
		if which == 30:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a320d0a68690d0a300d0a6e6f742061206669656c6420617420616c6c0d0a0d0a"
			size = 79
		# 31: one interim response
		if which == 31:
			hex = c"485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 65
		# 32: an interim response with fields
		if which == 32:
			hex = c"485454502f312e3120313033204561726c792048696e74730d0a4c696e6b3a203c2f7374796c652e6373733e3b2072656c3d7072656c6f61640d0a436f6e74656e742d4c656e6774683a2037370d0a0d0a485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 121
		# 33: an interim response whose lines are no fields
		if which == 33:
			hex = c"485454502f312e31203130322050726f63657373696e670d0a6e6f20636f6c6f6e20686572650d0a20666f6c6465640d0a0d0a485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 91
		# 34: four interim responses
		if which == 34:
			hex = c"485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 140
		# 35: 101 is skipped like any interim response
		if which == 35:
			hex = c"485454502f312e312031303120537769746368696e672050726f746f636f6c730d0a557067726164653a20776562736f636b65740d0a0d0a485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 96
		# 36: a redirect with a Location
		if which == 36:
			hex = c"485454502f312e312033303220466f756e640d0a4c6f636174696f6e3a202f6e6578743f783d310d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 62
		# 37: a redirect with an absolute Location and a body
		if which == 37:
			hex = c"485454502f312e3120333031204d6f766564205065726d616e656e746c790d0a4c6f636174696f6e3a20687474703a2f2f6578616d706c652e636f6d3a383038302f612f620d0a436f6e74656e742d4c656e6774683a20350d0a0d0a6d6f766564"
			size = 97
		# 38: 303
		if which == 38:
			hex = c"485454502f312e312033303320536565204f746865720d0a4c6f636174696f6e3a202f646f6e650d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 62
		# 39: 307 with a chunked body
		if which == 39:
			hex = c"485454502f312e31203330372054656d706f726172792052656469726563740d0a4c6f636174696f6e3a202f2f6f746865722e6578616d706c652f780d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a340d0a676f6e650d0a300d0a0d0a"
			size = 106
		# 40: 308
		if which == 40:
			hex = c"485454502f312e3120333038205065726d616e656e742052656469726563740d0a4c6f636174696f6e3a206e6578740d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 70
		# 41: a redirect without a Location
		if which == 41:
			hex = c"485454502f312e312033303220466f756e640d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 41
		# 42: a redirect with two Locations
		if which == 42:
			hex = c"485454502f312e312033303220466f756e640d0a4c6f636174696f6e3a202f610d0a6c6f636174696f6e3a202f620d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 69
		# 43: a redirect with an empty Location
		if which == 43:
			hex = c"485454502f312e312033303220466f756e640d0a4c6f636174696f6e3a0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 52
		# 44: 300, 304 and 305 are no redirects to follow
		if which == 44:
			hex = c"485454502f312e3120333030204d756c7469706c652043686f696365730d0a4c6f636174696f6e3a202f610d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 66
		# 45: a Location with control bytes
		if which == 45:
			hex = c"485454502f312e312033303220466f756e640d0a4c6f636174696f6e3a202f6101627fff20630d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 61
		# 46: values trimmed of spaces and tabs
		if which == 46:
			hex = c"485454502f312e3120323030204f4b0d0a582d5061646465643a2009202076616c7565207769746820207370616365732009200d0a582d456d7074793a0d0a582d426c616e6b3a2020200d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 97
		# 47: a field repeated
		if which == 47:
			hex = c"485454502f312e3120323030204f4b0d0a566172793a204163636570740d0a564152593a204f726967696e0d0a766172793a0d0a566172793a202a0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 82
		# 48: two Set-Cookie fields
		if which == 48:
			hex = c"485454502f312e3120323030204f4b0d0a5365742d436f6f6b69653a20613d313b20506174683d2f0d0a7365742d636f6f6b69653a2020623d323b20457870697265733d5765642c203231204f637420323032362030373a32383a303020474d54200d0a5345542d434f4f4b49453a0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 134
		# 49: a name that starts like Set-Cookie
		if which == 49:
			hex = c"485454502f312e3120323030204f4b0d0a5365742d436f6f6b6965323a206f6c643d310d0a5365742d436f6f6b693a206e6f0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 73
		# 50: every token character in a name
		if which == 50:
			hex = c"485454502f312e3120323030204f4b0d0a2123242526272a2b2d2e5e5f607c7e3039617a415a3a20746f6b656e0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 68
		# 51: a NUL byte ends the status line
		if which == 51:
			hex = c"485454502f312e31203230300020616e64206d6f72650d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 47
		# 52: a NUL byte in the reason phrase
		if which == 52:
			hex = c"485454502f312e3120323030204f004b0d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 41
		# 53: a NUL byte ends a value
		if which == 53:
			hex = c"485454502f312e3120323030204f4b0d0a582d4375743a206b657074200064726f7070656420200d0a582d476f6e653a2000616c6c0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 76
		# 54: a NUL byte ends a Set-Cookie
		if which == 54:
			hex = c"485454502f312e3120323030204f4b0d0a5365742d436f6f6b69653a20613d31003b20536563757265200d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 65
		# 55: a NUL byte after chunked
		if which == 55:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65642000677a69700d0a0d0a310d0a7a0d0a300d0a0d0a"
			size = 64
		# 56: a NUL byte ends a chunk size
		if which == 56:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a32007a7a0d0a68690d0a30000d0a0d0a"
			size = 63
		# 57: a NUL byte ends a Content-Length
		if which == 57:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a203200390d0a0d0a6f6b"
			size = 42
		# 58: control bytes inside a value
		if which == 58:
			hex = c"485454502f312e3120323030204f4b0d0a582d5261773a20610d6201637f64ff650d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 56
		# 59: control bytes in the reason phrase
		if which == 59:
			hex = c"485454502f312e312032303020017fff094f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 42
		# 60: a carriage return alone before the line feed pair
		if which == 60:
			hex = c"485454502f312e3120323030204f4b0d0a582d43523a20760d0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 48
		# 61: a body of every byte value
		if which == 61:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a203235360d0a0d0a000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"
			size = 296
		# 62: chunked data of every byte value
		if which == 62:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a38300d0a000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f505152535455565758595a5b5c5d5e5f606162636465666768696a6b6c6d6e6f707172737475767778797a7b7c7d7e7f0d0a38300d0a808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebfc0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff0d0a300d0a0d0a"
			size = 320
		# 63: a body that holds a response
		if which == 63:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a2033380d0a0d0a485454502f312e312035303020496e6e65720d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 80
		# 64: a body to the end that holds chunk syntax
		if which == 64:
			hex = c"485454502f312e3120323030204f4b0d0a0d0a350d0a68656c6c6f0d0a300d0a0d0a"
			size = 34
		# 65: status 999
		if which == 65:
			hex = c"485454502f312e312039393920556e757375616c0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 43
		# 66: status 100 alone then a response
		if which == 66:
			hex = c"485454502f312e3120313939204f64640d0a0d0a485454502f312e3120323030204f4b0d0a0d0a"
			size = 39
		# 67: no bytes at all
		# 68: an empty line first
		if which == 68:
			hex = c"0d0a485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 40
		# 69: a request where a response should be
		if which == 69:
			hex = c"474554202f20485454502f312e310d0a486f73743a20680d0a0d0a"
			size = 27
		# 70: a version in small letters
		if which == 70:
			hex = c"687474702f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 38
		# 71: HTTP/2
		if which == 71:
			hex = c"485454502f3220323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 36
		# 72: HTTP/2.0
		if which == 72:
			hex = c"485454502f322e3020323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 38
		# 73: HTTP/1.x
		if which == 73:
			hex = c"485454502f312e7820323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 38
		# 74: HTTP/1.10
		if which == 74:
			hex = c"485454502f312e313020323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 39
		# 75: two spaces before the status
		if which == 75:
			hex = c"485454502f312e312020323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 39
		# 76: a tab before the status
		if which == 76:
			hex = c"485454502f312e3109323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 38
		# 77: a status of two digits
		if which == 77:
			hex = c"485454502f312e31203230204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 37
		# 78: a status of four digits
		if which == 78:
			hex = c"485454502f312e312032303030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 39
		# 79: a status glued to the reason
		if which == 79:
			hex = c"485454502f312e31203230304f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 37
		# 80: a status below 100
		if which == 80:
			hex = c"485454502f312e3120303939204c6f770d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 39
		# 81: a status in letters
		if which == 81:
			hex = c"485454502f312e3120616263204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 38
		# 82: a status with a sign
		if which == 82:
			hex = c"485454502f312e31202b3230204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 38
		# 83: no status
		if which == 83:
			hex = c"485454502f312e310d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 31
		# 84: no status after the space
		if which == 84:
			hex = c"485454502f312e31200d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 32
		# 85: a space first
		if which == 85:
			hex = c"20485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 39
		# 86: a NUL byte in the version
		if which == 86:
			hex = c"485454502f31002e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 39
		# 87: a NUL byte in the status
		if which == 87:
			hex = c"485454502f312e312032003030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 39
		# 88: a field without a colon
		if which == 88:
			hex = c"485454502f312e3120323030204f4b0d0a4e6f436f6c6f6e486572650d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 51
		# 89: a space before the colon
		if which == 89:
			hex = c"485454502f312e3120323030204f4b0d0a582d5370616365203a20760d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 51
		# 90: a folded line
		if which == 90:
			hex = c"485454502f312e3120323030204f4b0d0a582d466f6c643a20610d0a20620d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 53
		# 91: a line that starts with a tab
		if which == 91:
			hex = c"485454502f312e3120323030204f4b0d0a09583a20610d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 45
		# 92: an empty name
		if which == 92:
			hex = c"485454502f312e3120323030204f4b0d0a3a20760d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 43
		# 93: a name that is no token
		if which == 93:
			hex = c"485454502f312e3120323030204f4b0d0a5820593a20760d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 46
		# 94: a NUL byte in a name
		if which == 94:
			hex = c"485454502f312e3120323030204f4b0d0a5800593a20760d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 46
		# 95: a high byte in a name
		if which == 95:
			hex = c"485454502f312e3120323030204f4b0d0a58e93a20760d0a436f6e74656e742d4c656e6774683a20300d0a0d0a"
			size = 45
		# 96: fields read before a bad one are kept
		if which == 96:
			hex = c"485454502f312e3120323030204f4b0d0a582d46697273743a20310d0a5365742d436f6f6b69653a206b6570743d310d0a626164206c696e650d0a582d4c6173743a20320d0a0d0a"
			size = 72
		# 97: Transfer-Encoding: gzip
		if which == 97:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a20677a69700d0a0d0a68656c6c6f"
			size = 49
		# 98: Transfer-Encoding: gzip, chunked
		if which == 98:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a20677a69702c206368756e6b65640d0a0d0a300d0a0d0a"
			size = 58
		# 99: Transfer-Encoding twice
		if which == 99:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a300d0a0d0a"
			size = 80
		# 100: Transfer-Encoding empty
		if which == 100:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a0d0a0d0a"
			size = 39
		# 101: Transfer-Encoding empty, then chunked
		if which == 101:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a300d0a0d0a"
			size = 72
		# 102: Transfer-Encoding: chunkedx
		if which == 102:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b6564780d0a0d0a"
			size = 48
		# 103: Transfer-Encoding: identity with a Content-Length
		if which == 103:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206964656e746974790d0a436f6e74656e742d4c656e6774683a20350d0a0d0a68656c6c6f"
			size = 72
		# 104: Content-Length empty
		if which == 104:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a0d0a0d0a"
			size = 36
		# 105: Content-Length in letters
		if which == 105:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a206162630d0a0d0a"
			size = 40
		# 106: Content-Length negative
		if which == 106:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a202d310d0a0d0a"
			size = 39
		# 107: Content-Length with a sign
		if which == 107:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a202b350d0a0d0a68656c6c6f"
			size = 44
		# 108: Content-Length of two numbers
		if which == 108:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a203520350d0a0d0a68656c6c6f"
			size = 45
		# 109: Content-Length in hex
		if which == 109:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a203078350d0a0d0a68656c6c6f"
			size = 45
		# 110: Content-Length twice, the same
		if which == 110:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20350d0a436f6e74656e742d4c656e6774683a20350d0a0d0a68656c6c6f"
			size = 62
		# 111: Content-Length twice, different
		if which == 111:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20350d0a436f6e74656e742d4c656e6774683a20360d0a0d0a68656c6c6f21"
			size = 63
		# 112: Content-Length one over the cap
		if which == 112:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20313037333734313832350d0a0d0a"
			size = 47
		# 113: Content-Length of twenty digits
		if which == 113:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a2039393939393939393939393939393939393939390d0a0d0a"
			size = 57
		# 114: Content-Length 4294967301
		if which == 114:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20343239343936373330310d0a0d0a68656c6c6f"
			size = 52
		# 115: Content-Length 2147483648
		if which == 115:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20323134373438333634380d0a0d0a68656c6c6f"
			size = 52
		# 116: a gigabyte announced and nothing sent
		if which == 116:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20313037333734313832340d0a0d0a"
			size = 47
		# 117: a body cut short
		if which == 117:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a2031300d0a0d0a68656c6c6f"
			size = 44
		# 118: megabytes announced, five bytes sent
		if which == 118:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20383338383630380d0a0d0a68656c6c6f"
			size = 49
		# 119: a chunk size that is empty
		if which == 119:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a0d0a68656c6c6f0d0a300d0a0d0a"
			size = 61
		# 120: a chunk size in other letters
		if which == 120:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a7a7a0d0a68656c6c6f0d0a300d0a0d0a"
			size = 63
		# 121: a chunk size that is negative
		if which == 121:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a2d310d0a68656c6c6f0d0a300d0a0d0a"
			size = 63
		# 122: a space before a chunk size
		if which == 122:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a20350d0a68656c6c6f0d0a300d0a0d0a"
			size = 63
		# 123: a letter after a chunk size
		if which == 123:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3520780d0a68656c6c6f0d0a300d0a0d0a"
			size = 64
		# 124: a chunk size with 0x
		if which == 124:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3078350d0a68656c6c6f0d0a300d0a0d0a"
			size = 64
		# 125: a chunk one over the cap
		if which == 125:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3830303030310d0a68656c6c6f0d0a300d0a0d0a"
			size = 67
		# 126: a chunk size of sixteen digits
		if which == 126:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a666666666666666666666666666666660d0a68656c6c6f0d0a300d0a0d0a"
			size = 77
		# 127: a chunk of the cap, cut short
		if which == 127:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a3830303030300d0a68656c6c6f0d0a300d0a0d0a"
			size = 67
		# 128: a second chunk size that is bad
		if which == 128:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d0a78797a0d0a"
			size = 62
		# 129: a byte where a chunk should end
		if which == 129:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f580d0a300d0a0d0a"
			size = 63
		# 130: a carriage return and a byte where a chunk should end
		if which == 130:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d580a300d0a0d0a"
			size = 63
		# 131: the end where a chunk should end
		if which == 131:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f"
			size = 55
		# 132: the end after a chunk's carriage return
		if which == 132:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d"
			size = 56
		# 133: the end before a chunk size
		if which == 133:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d0a"
			size = 57
		# 134: the end before the first chunk size
		if which == 134:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a"
			size = 47
		# 135: the end in a chunk size
		if which == 135:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d0a31"
			size = 58
		# 136: the end in a chunk
		if which == 136:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c"
			size = 53
		# 137: the end before the trailers end
		if which == 137:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d0a300d0a"
			size = 60
		# 138: the end in a trailer
		if which == 138:
			hex = c"485454502f312e3120323030204f4b0d0a5472616e736665722d456e636f64696e673a206368756e6b65640d0a0d0a350d0a68656c6c6f0d0a300d0a582d543a2076"
			size = 66
		# 139: the end in the status line
		if which == 139:
			hex = c"485454502f312e312032"
			size = 10
		# 140: the end after the status line
		if which == 140:
			hex = c"485454502f312e3120323030204f4b0d0a"
			size = 17
		# 141: the end in a header line
		if which == 141:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c65"
			size = 27
		# 142: the end before the blank line
		if which == 142:
			hex = c"485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20300d0a"
			size = 36
		# 143: a carriage return and no more
		if which == 143:
			hex = c"0d"
			size = 1
		# 144: the end after an interim response
		if which == 144:
			hex = c"485454502f312e312031303020436f6e74696e75650d0a0d0a"
			size = 25
		# 145: the end in an interim response
		if which == 145:
			hex = c"485454502f312e312031303020436f6e74696e75650d0a583a20310d0a"
			size = 29
		# 146: the end in the status line after an interim response
		if which == 146:
			hex = c"485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e31203230"
			size = 36
		# 147: five interim responses
		if which == 147:
			hex = c"485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e312031303020436f6e74696e75650d0a0d0a485454502f312e3120323030204f4b0d0a436f6e74656e742d4c656e6774683a20320d0a0d0a6f6b"
			size = 165
		# 148: a bad status line after an interim response
		if which == 148:
			hex = c"485454502f312e312031303020436f6e74696e75650d0a0d0a4e4f50450d0a0d0a"
			size = 33
		# 149: a TLS record
		if which == 149:
			hex = c"160303007a020000760303000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f303132333435363738393a3b"
			size = 71
		if (index >= 0 && index < size): value = http_response_corpus_digit(hex[index * 2]) * 16 + http_response_corpus_digit(hex[index * 2 + 1])
	return value
