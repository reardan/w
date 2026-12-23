# wbuild: name=net_tls_test x64
/*
Tests for the TLS 1.3 client (libs/standard/net/tls.w), issue #201.

Everything runs offline against checked-in fixtures -- no network, no
openssl. The core correctness test replays the RFC 8448 section 3 "Simple
1-RTT Handshake" trace through the real client state machine.

The RFC 8448 replay uses its real AES-128-GCM suite, traffic secrets,
CertificateVerify, and Finished MACs. AES-GCM has independent NIST vectors.

Record-layer units: AEAD nonce construction vs a known vector, an AEAD round
trip through the record framing, fragmented-handshake reassembly and
max-length enforcement. Negative/fail-closed tests: a bad server Finished
MAC, a tampered ciphertext byte (bad_record_mac), a CertificateVerify
signature mismatch, a chain that fails x509_verify_chain, a fatal alert, and
that a unsupported-suite ServerHello is rejected by default.
*/
import lib.testing
import lib.memory
import libs.standard.crypto.sha2
import libs.standard.crypto.chacha20poly1305
import libs.standard.net.tls
import lib.hex
import lib.mem


# ---- hex helpers --------------------------------------------------------------

void tlst_assert_hex(char* want_hex, char* got, int got_len):
	char* got_hex = hex_encode(got, got_len)
	assert_strings_equal(want_hex, got_hex)
	free(got_hex)


char* tlst_concat(char* a, int alen, char* b, int blen, int* out_len):
	char* out = cast(char*, malloc(alen + blen))
	mem_copy(out, a, alen)
	for i in range(blen): out[alen + i] = b[i]
	*out_len = alen + blen
	return out


# Derive the AES-128-GCM record key (16) + iv (12) for a traffic secret (hex).
void tlst_keys_from_secret(char* secret_hex, char* out_key, char* out_iv):
	int slen = 0
	char* secret = hex_decode_loose(secret_hex, &slen)
	tls13_hkdf_expand_label(WHASH_SHA256, secret, c"key", 3, c"", 0, out_key, 16)
	tls13_hkdf_expand_label(WHASH_SHA256, secret, c"iv", 2, c"", 0, out_iv, 12)
	free(secret)


# Build a full encrypted TLSCiphertext record (header || ciphertext || tag):
# inner = plain || inner_ct, sealed under key/iv/seq with the record header as
# additional_data -- exactly what tls_send_record produces.
char* tlst_enc_record(char* key, char* iv, int seq_hi, int seq_lo, char* plain, int plain_len, int inner_ct, int* out_len):
	int inner_len = plain_len + 1
	int rec_len = inner_len + 16
	char* rec = cast(char*, malloc(5 + rec_len))
	rec[0] = 23
	rec[1] = 3
	rec[2] = 3
	rec[3] = (rec_len >> 8) & 255
	rec[4] = rec_len & 255
	char* inner = cast(char*, malloc(inner_len))
	mem_copy(inner, plain, plain_len)
	inner[plain_len] = inner_ct & 255
	char* nonce = cast(char*, malloc(12))
	tls_nonce(iv, seq_hi, seq_lo, nonce)
	char* ct = cast(char*, malloc(inner_len))
	char* tag = cast(char*, malloc(16))
	aes_gcm_key* aes = aes_gcm_key_new(key, 16)
	assert_equal(1, aes_gcm_seal(aes, nonce, rec, 5, inner, inner_len, ct, tag))
	aes_gcm_key_free(aes)
	int i = 0
	while (i < inner_len):
		rec[5 + i] = ct[i]
		i = i + 1
	i = 0
	while (i < 16):
		rec[5 + inner_len + i] = tag[i]
		i = i + 1
	free(inner)
	free(nonce)
	free(ct)
	free(tag)
	*out_len = 5 + rec_len
	return rec


# Decrypt an encrypted record. Returns the inner content type; *out_len gets
# the content length and out_plain (>= rec_len) receives the content bytes.
int tlst_dec_record(char* key, char* iv, int seq_hi, int seq_lo, char* rec, int rec_len, char* out_plain, int* out_len):
	int rlen = ((rec[3] & 255) << 8) | (rec[4] & 255)
	int ct_len = rlen - 16
	char* nonce = cast(char*, malloc(12))
	tls_nonce(iv, seq_hi, seq_lo, nonce)
	char* plain = cast(char*, malloc(ct_len))
	aes_gcm_key* aes = aes_gcm_key_new(key, 16)
	int ok = aes_gcm_open(aes, nonce, rec, 5, rec + 5, ct_len, rec + 5 + ct_len, plain)
	aes_gcm_key_free(aes)
	asserts(c"tlst_dec_record: open failed", ok != 0)
	int p = ct_len - 1
	while ((p >= 0) && (plain[p] == 0)): p = p - 1
	int inner_type = plain[p] & 255
	mem_copy(out_plain, plain, p)
	*out_len = p
	free(nonce)
	free(plain)
	return inner_type


# ---- RFC 8448 section 3 constants ---------------------------------------------

char* rfc_client_hello_hex():
	return c"010000c00303cb34ecb1e78163ba1c38c6dacb196a6dffa21a8d9912ec18a2ef6283024dece7000006130113031302010000910000000b0009000006736572766572ff01000100000a00140012001d0017001800190100010101020103010400230000003300260024001d002099381de560e4bd43d23d8e435a7dbafeb3c06e51c13cae4d5413691e529aaf2c002b0003020304000d0020001e040305030603020308040805080604010501060102010402050206020202002d00020101001c00024001"


char* rfc_server_hello_hex():
	return c"020000560303a6af06a4121860dc5e6e60249cd34c95930c8ac5cb1434dac155772ed3e2692800130100002e00330024001d0020c9828876112095fe66762bdbf7c672e156d6cc253b833df1dd69b1b04e751f0f002b00020304"


char* rfc_client_priv_hex():
	return c"49af42ba7f7994852d713ef2784bcbcaa7911de26adc5642cb634540e7ea5005"


char* rfc_flight_plain_hex():
	return c"080000240022000a00140012001d00170018001901000101010201030104001c00024001000000000b0001b9000001b50001b0308201ac30820115a003020102020102300d06092a864886f70d01010b0500300e310c300a06035504031303727361301e170d3136303733303031323335395a170d3236303733303031323335395a300e310c300a0603550403130372736130819f300d06092a864886f70d010101050003818d0030818902818100b4bb498f8279303d980836399b36c6988c0c68de55e1bdb826d3901a2461eafd2de49a91d015abbc9a95137ace6c1af19eaa6af98c7ced43120998e187a80ee0ccb0524b1b018c3e0b63264d449a6d38e22a5fda430846748030530ef0461c8ca9d9efbfae8ea6d1d03e2bd193eff0ab9a8002c47428a6d35a8d88d79f7f1e3f0203010001a31a301830090603551d1304023000300b0603551d0f0404030205a0300d06092a864886f70d01010b05000381810085aad2a0e5b9276b908c65f73a7267170618a54c5f8a7b337d2df7a594365417f2eae8f8a58c8f8172f9319cf36b7fd6c55b80f21a03015156726096fd335e5e67f2dbf102702e608ccae6bec1fc63a42a99be5c3eb7107c3c54e9b9eb2bd5203b1c3b84e0a8b2f759409ba3eac9d91d402dcc0cc8f8961229ac9187b42b4de100000f000084080400805a747c5d88fa9bd2e55ab085a61015b7211f824cd484145ab3ff52f1fda8477b0b7abc90db78e2d33a5c141a078653fa6bef780c5ea248eeaaa785c4f394cab6d30bbe8d4859ee511f602957b15411ac027671459e46445c9ea58c181e818e95b8c3fb0bf3278409d3be152a3da5043e063dda65cdf5aea20d53dfacd42f74f3140000209b9b141d906337fbd2cbdce71df4deda4ab42c309572cb7fffee5454b78f0718"


char* rfc_shts_hex():
	return c"b67b7d690cc16c4e75e54213cb2d37b4e9c912bcded9105d42befd59d391ad38"


char* rfc_chts_hex():
	return c"b3eddb126e067f35a780b3abf45e2d8f3b1a950738f52e9600746a0e27a55a21"


char* rfc_c_ap_hex():
	return c"9e40646ce79a7f9dc05af8889bce6552875afa0b06df0087f792ebb7c17504a5"


char* rfc_s_ap_hex():
	return c"a11af9f05531f856ad47116b45a950328204b4f44bfb6b3a4b4f1f3fcb631643"


char* rfc_client_finished_vd_hex():
	return c"a8ec436d677634ae525ac1fcebe11a039ec17694fac6e98527b642f2edd5ce61"


char* rfc_app_plain_hex():
	return c"000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f202122232425262728292a2b2c2d2e2f3031"


# Assemble the on-the-wire server flight: the plaintext ServerHello record
# followed by the server's handshake flight re-sealed with ChaCha20 keys
# derived from the RFC server handshake secret (sequence 0). tamper_off flips
# one plaintext byte before sealing; ct_tamper_off flips one ciphertext byte
# after sealing (pass -1 for none).
char* tlst_build_server_bytes(int tamper_off, int tamper_val, int ct_tamper_off, int* out_len):
	int sh_len = 0
	char* sh = hex_decode_loose(rfc_server_hello_hex(), &sh_len)
	char* sh_rec = cast(char*, malloc(5 + sh_len))
	sh_rec[0] = 22
	sh_rec[1] = 3
	sh_rec[2] = 3
	sh_rec[3] = (sh_len >> 8) & 255
	sh_rec[4] = sh_len & 255
	for i in range(sh_len): sh_rec[5 + i] = sh[i]
	int sh_rec_len = 5 + sh_len

	int flen = 0
	char* flight = hex_decode_loose(rfc_flight_plain_hex(), &flen)
	if (tamper_off >= 0): flight[tamper_off] = tamper_val & 255
	char* key = cast(char*, malloc(32))
	char* iv = cast(char*, malloc(12))
	tlst_keys_from_secret(rfc_shts_hex(), key, iv)
	int frec_len = 0
	char* frec = tlst_enc_record(key, iv, 0, 0, flight, flen, 22, &frec_len)
	if (ct_tamper_off >= 0): frec[ct_tamper_off] = cast(char, frec[ct_tamper_off] ^ 0xff)

	int total = 0
	char* out = tlst_concat(sh_rec, sh_rec_len, frec, frec_len, &total)
	free(sh)
	free(sh_rec)
	free(flight)
	free(key)
	free(iv)
	free(frec)
	*out_len = total
	return out


# Set the standard RFC-replay knobs on a config: skip chain build (the RFC
# test cert is self-signed), accept the trace's AES suite id, inject the
# recorded ClientHello and client private key.
tls_config* tlst_replay_config(char* ch, int ch_len, char* priv):
	tls_config* cfg = tls_config_new()
	cfg.insecure_skip_verify = 1
	cfg.test_priv = priv
	cfg.test_client_hello = ch
	cfg.test_client_hello_len = ch_len
	return cfg


# ---- core: RFC 8448 section 3 trace -------------------------------------------

void test_rfc8448_full_handshake():
	int ch_len = 0
	char* ch = hex_decode_loose(rfc_client_hello_hex(), &ch_len)
	int priv_len = 0
	char* priv = hex_decode_loose(rfc_client_priv_hex(), &priv_len)
	tls_config* cfg = tlst_replay_config(ch, ch_len, priv)

	int sb_len = 0
	char* server_bytes = tlst_build_server_bytes(0 - 1, 0, 0 - 1, &sb_len)

	tls_conn* c = tls_connect_mem(server_bytes, sb_len, c"server", cfg)
	# A non-null connection means: ServerHello parsed, ECDHE derived, the RFC
	# CertificateVerify RSA-PSS signature verified over our transcript, and the
	# RFC server Finished MAC matched -- the whole flight is authentic.
	asserts(c"tls: RFC 8448 handshake must succeed", c != 0)

	# Derived traffic secrets match the RFC trace exactly.
	tlst_assert_hex(rfc_chts_hex(), c.c_hs_secret, 32)
	tlst_assert_hex(rfc_shts_hex(), c.s_hs_secret, 32)
	tlst_assert_hex(rfc_c_ap_hex(), c.c_ap_secret, 32)
	tlst_assert_hex(rfc_s_ap_hex(), c.s_ap_secret, 32)

	# The client output = ClientHello plaintext record + client Finished record.
	# Decrypt the Finished record (client handshake keys from CHTS) and check
	# its verify_data equals the RFC's recorded value.
	int out_len = 0
	char* out = tls_mem_take_output(c, &out_len)
	int ch_rec_len = 5 + (((out[3] & 255) << 8) | (out[4] & 255))
	char* c_hs_key = cast(char*, malloc(32))
	char* c_hs_iv = cast(char*, malloc(12))
	tlst_keys_from_secret(rfc_chts_hex(), c_hs_key, c_hs_iv)
	char* fin_plain = cast(char*, malloc(out_len))
	int fin_plain_len = 0
	int fin_type = tlst_dec_record(c_hs_key, c_hs_iv, 0, 0, out + ch_rec_len, out_len - ch_rec_len, fin_plain, &fin_plain_len)
	# Inner record content type is handshake; the message is a Finished.
	assert_equal(TLS_CT_HANDSHAKE, fin_type)
	assert_equal(TLS_HS_FINISHED, fin_plain[0] & 255)
	# Finished message = type(1) + len(3) + verify_data(32).
	assert_equal(36, fin_plain_len)
	tlst_assert_hex(rfc_client_finished_vd_hex(), fin_plain + 4, 32)

	free(fin_plain)
	free(c_hs_key)
	free(c_hs_iv)
	free(out)
	tls_conn_free(c)
	tls_config_free(cfg)
	free(server_bytes)
	free(ch)
	free(priv)


# Post-handshake data path: read/write/close through the real record layer,
# keyed from the RFC application traffic secrets (round-trip plaintext).
void test_rfc8448_application_data():
	int ch_len = 0
	char* ch = hex_decode_loose(rfc_client_hello_hex(), &ch_len)
	int priv_len = 0
	char* priv = hex_decode_loose(rfc_client_priv_hex(), &priv_len)
	tls_config* cfg = tlst_replay_config(ch, ch_len, priv)
	int sb_len = 0
	char* server_bytes = tlst_build_server_bytes(0 - 1, 0, 0 - 1, &sb_len)
	tls_conn* c = tls_connect_mem(server_bytes, sb_len, c"server", cfg)
	asserts(c"tls: handshake for appdata test", c != 0)

	int junk_len = 0
	char* junk = tls_mem_take_output(c, &junk_len)
	free(junk)

	int app_len = 0
	char* app_plain = hex_decode_loose(rfc_app_plain_hex(), &app_len)
	char* s_ap_key = cast(char*, malloc(32))
	char* s_ap_iv = cast(char*, malloc(12))
	tlst_keys_from_secret(rfc_s_ap_hex(), s_ap_key, s_ap_iv)
	char* c_ap_key = cast(char*, malloc(32))
	char* c_ap_iv = cast(char*, malloc(12))
	tlst_keys_from_secret(rfc_c_ap_hex(), c_ap_key, c_ap_iv)

	# Read: feed a server application_data record (server app seq 0).
	int srec_len = 0
	char* srec = tlst_enc_record(s_ap_key, s_ap_iv, 0, 0, app_plain, app_len, 23, &srec_len)
	tls_mem_feed(c, srec, srec_len)
	char* rbuf = cast(char*, malloc(256))
	int got = tls_read(c, rbuf, 256)
	assert_equal(app_len, got)
	tlst_assert_hex(rfc_app_plain_hex(), rbuf, got)

	# Write: decrypt our emitted record (client app seq 0) and check plaintext.
	assert_equal(app_len, tls_write(c, app_plain, app_len))
	int wlen = 0
	char* wout = tls_mem_take_output(c, &wlen)
	char* wplain = cast(char*, malloc(wlen))
	int wplain_len = 0
	int wtype = tlst_dec_record(c_ap_key, c_ap_iv, 0, 0, wout, wlen, wplain, &wplain_len)
	assert_equal(TLS_CT_APPLICATION_DATA, wtype)
	assert_equal(app_len, wplain_len)
	tlst_assert_hex(rfc_app_plain_hex(), wplain, wplain_len)
	free(wout)
	free(wplain)

	# close_notify from tls_close-style path (client app seq 1 after one record).
	tls_send_alert(c, TLS_ALERT_WARNING, TLS_ALERT_CLOSE_NOTIFY)
	int clen = 0
	char* cout = tls_mem_take_output(c, &clen)
	char* cplain = cast(char*, malloc(clen))
	int cplain_len = 0
	int ctype = tlst_dec_record(c_ap_key, c_ap_iv, 0, 1, cout, clen, cplain, &cplain_len)
	assert_equal(TLS_CT_ALERT, ctype)
	assert_equal(2, cplain_len)
	assert_equal(TLS_ALERT_CLOSE_NOTIFY, cplain[1] & 255)
	free(cout)
	free(cplain)

	# A server close_notify (server app seq 1) is a clean EOF.
	char* alert = cast(char*, malloc(2))
	alert[0] = 1
	alert[1] = 0
	int carec_len = 0
	char* carec = tlst_enc_record(s_ap_key, s_ap_iv, 0, 1, alert, 2, 21, &carec_len)
	tls_mem_feed(c, carec, carec_len)
	assert_equal(0, tls_read(c, rbuf, 256))
	free(alert)
	free(carec)

	free(rbuf)
	free(srec)
	free(app_plain)
	free(s_ap_key)
	free(s_ap_iv)
	free(c_ap_key)
	free(c_ap_iv)
	tls_conn_free(c)
	tls_config_free(cfg)
	free(server_bytes)
	free(ch)
	free(priv)


# ---- record-layer units -------------------------------------------------------

void test_nonce_construction():
	int iv_len = 0
	char* iv = hex_decode_loose(c"5d313eb2671276ee13000b30", &iv_len)
	char* out = cast(char*, malloc(12))
	# seq 0 => nonce == iv.
	tls_nonce(iv, 0, 0, out)
	tlst_assert_hex(c"5d313eb2671276ee13000b30", out, 12)
	# Sequence touching all 8 low bytes: iv XOR 01 02 03 04 05 06 07 08.
	tls_nonce(iv, 0x01020304, 0x05060708, out)
	tlst_assert_hex(c"5d313eb2661075ea16060c38", out, 12)
	free(iv)
	free(out)


# Seal a record through the framing with tls_send_record, then read it back
# with tls_recv_record using matching keys; the payload and type must survive.
void test_record_roundtrip():
	tls_config* cfg = tls_config_new()
	tls_conn* c = tls_conn_new(0 - 1, 1, cfg)
	int i = 0
	while (i < 32):
		c.w_key[i] = i + 1
		c.r_key[i] = i + 1
		i = i + 1
	i = 0
	while (i < 12):
		c.w_iv[i] = i + 100
		c.r_iv[i] = i + 100
		i = i + 1
	c.w_active = 1
	c.r_active = 1

	char* msg = c"hello record layer"
	int mlen = strlen(msg)
	asserts(c"tls: send record", tls_send_record(c, TLS_CT_APPLICATION_DATA, msg, mlen, 1) != 0)
	int reclen = 0
	char* rec = tls_mem_take_output(c, &reclen)
	tls_mem_feed(c, rec, reclen)
	int rtype = 0
	char* data = 0
	int dlen = 0
	asserts(c"tls: recv record", tls_recv_record(c, &rtype, &data, &dlen) != 0)
	assert_equal(TLS_CT_APPLICATION_DATA, rtype)
	assert_equal(mlen, dlen)
	char* want = hex_encode(msg, mlen)
	tlst_assert_hex(want, data, dlen)
	free(want)
	free(data)
	free(rec)
	tls_conn_free(c)
	tls_config_free(cfg)


# A handshake message split across two records must reassemble.
void test_fragmented_handshake():
	tls_config* cfg = tls_config_new()
	tls_conn* c = tls_conn_new(0 - 1, 1, cfg)
	# Message: EncryptedExtensions header (08 00 00 10) + 16 body bytes.
	char* m = cast(char*, malloc(20))
	m[0] = 8
	m[1] = 0
	m[2] = 0
	m[3] = 16
	int i = 0
	while (i < 16):
		m[4 + i] = i
		i = i + 1
	char* r1 = cast(char*, malloc(13))
	r1[0] = 22
	r1[1] = 3
	r1[2] = 3
	r1[3] = 0
	r1[4] = 8
	i = 0
	while (i < 8):
		r1[5 + i] = m[i]
		i = i + 1
	char* r2 = cast(char*, malloc(17))
	r2[0] = 22
	r2[1] = 3
	r2[2] = 3
	r2[3] = 0
	r2[4] = 12
	i = 0
	while (i < 12):
		r2[5 + i] = m[8 + i]
		i = i + 1
	tls_mem_feed(c, r1, 13)
	tls_mem_feed(c, r2, 17)

	int htype = 0
	char* hmsg = 0
	int hlen = 0
	asserts(c"tls: reassemble", tls_next_hs_msg(c, &htype, &hmsg, &hlen) != 0)
	assert_equal(8, htype)
	assert_equal(20, hlen)
	char* want = hex_encode(m, 20)
	tlst_assert_hex(want, hmsg, hlen)
	free(want)

	free(m)
	free(r1)
	free(r2)
	tls_conn_free(c)
	tls_config_free(cfg)


# A record whose length field exceeds the ciphertext cap is rejected.
void test_max_length_enforced():
	tls_config* cfg = tls_config_new()
	tls_conn* c = tls_conn_new(0 - 1, 1, cfg)
	# Header advertising 0x4200 = 16896 > 16640 bytes.
	char* hdr = cast(char*, malloc(5))
	hdr[0] = 23
	hdr[1] = 3
	hdr[2] = 3
	hdr[3] = 0x42
	hdr[4] = 0x00
	tls_mem_feed(c, hdr, 5)
	int rtype = 0
	char* data = 0
	int dlen = 0
	assert_equal(0, tls_recv_record(c, &rtype, &data, &dlen))
	assert_equal(1, c.broken)
	free(hdr)
	tls_conn_free(c)
	tls_config_free(cfg)


# ---- negative / fail-closed ---------------------------------------------------

# A single flipped byte in the server Finished verify_data must fail closed.
void test_bad_server_finished():
	int ch_len = 0
	char* ch = hex_decode_loose(rfc_client_hello_hex(), &ch_len)
	int priv_len = 0
	char* priv = hex_decode_loose(rfc_client_priv_hex(), &priv_len)
	tls_config* cfg = tlst_replay_config(ch, ch_len, priv)
	# The server Finished verify_data is the last 32 bytes of the flight
	# plaintext; flip its last byte.
	int flen = 0
	char* flight = hex_decode_loose(rfc_flight_plain_hex(), &flen)
	int off = flen - 1
	free(flight)
	int sb_len = 0
	char* server_bytes = tlst_build_server_bytes(off, 0x99, 0 - 1, &sb_len)
	tls_conn* c = tls_connect_mem(server_bytes, sb_len, c"server", cfg)
	asserts(c"tls: bad Finished must fail", c == 0)
	free(server_bytes)
	free(ch)
	free(priv)
	tls_config_free(cfg)


# Flipping a ciphertext byte in the flight record must trip bad_record_mac.
void test_tampered_record():
	int ch_len = 0
	char* ch = hex_decode_loose(rfc_client_hello_hex(), &ch_len)
	int priv_len = 0
	char* priv = hex_decode_loose(rfc_client_priv_hex(), &priv_len)
	tls_config* cfg = tlst_replay_config(ch, ch_len, priv)
	# frec index 25 is inside the ciphertext (past the 5-byte header).
	int sb_len = 0
	char* server_bytes = tlst_build_server_bytes(0 - 1, 0, 25, &sb_len)
	tls_conn* c = tls_connect_mem(server_bytes, sb_len, c"server", cfg)
	asserts(c"tls: tampered record must fail", c == 0)
	free(server_bytes)
	free(ch)
	free(priv)
	tls_config_free(cfg)


# Corrupting the CertificateVerify signature must fail even with
# insecure_skip_verify (the signature is checked independently of the chain).
void test_bad_certverify():
	int ch_len = 0
	char* ch = hex_decode_loose(rfc_client_hello_hex(), &ch_len)
	int priv_len = 0
	char* priv = hex_decode_loose(rfc_client_priv_hex(), &priv_len)
	tls_config* cfg = tlst_replay_config(ch, ch_len, priv)
	# EE (4 + 0x24 = 40) + Certificate (4 + 0x1b9 = 445) + CertVerify header (4)
	# + scheme (2) + siglen (2) = 493; +10 lands inside the signature.
	int cv_sig_off = 40 + 445 + 8 + 10
	int sb_len = 0
	char* server_bytes = tlst_build_server_bytes(cv_sig_off, 0x00, 0 - 1, &sb_len)
	tls_conn* c = tls_connect_mem(server_bytes, sb_len, c"server", cfg)
	asserts(c"tls: bad CertificateVerify must fail", c == 0)
	free(server_bytes)
	free(ch)
	free(priv)
	tls_config_free(cfg)


# With verification ON, the RFC test certificate lacks a matching SAN.
# Preserve the X.509 reason through the TLS API. Use an explicit test root
# so the result is independent of the host trust store.
void test_chain_verification_fails():
	int ch_len = 0
	char* ch = hex_decode_loose(rfc_client_hello_hex(), &ch_len)
	int priv_len = 0
	char* priv = hex_decode_loose(rfc_client_priv_hex(), &priv_len)
	tls_config* cfg = tls_config_new()
	cfg.insecure_skip_verify = 0        # verification ON
	cfg.trust_store_path = c"libs/standard/net/x509_fixtures/ca_rsa.pem"


	cfg.has_now_unix = 1
	cfg.now_unix = 1500000000           # 2017, inside the cert's validity
	cfg.test_priv = priv
	cfg.test_client_hello = ch
	cfg.test_client_hello_len = ch_len
	int sb_len = 0
	char* server_bytes = tlst_build_server_bytes(0 - 1, 0, 0 - 1, &sb_len)
	tls_conn* c = tls_connect_mem(server_bytes, sb_len, c"rsa", cfg)
	asserts(c"tls: untrusted chain must fail", c == 0)
	assert_strings_equal(c"x509: hostname mismatch", tls_last_error(cfg))
	free(server_bytes)
	free(ch)
	free(priv)
	tls_config_free(cfg)


# A fatal alert in place of the ServerHello tears the handshake down cleanly.
void test_fatal_alert():
	int ch_len = 0
	char* ch = hex_decode_loose(rfc_client_hello_hex(), &ch_len)
	int priv_len = 0
	char* priv = hex_decode_loose(rfc_client_priv_hex(), &priv_len)
	tls_config* cfg = tlst_replay_config(ch, ch_len, priv)
	# Plaintext alert record: level fatal (2), description handshake_failure (40).
	char* alert = cast(char*, malloc(7))
	alert[0] = 21
	alert[1] = 3
	alert[2] = 3
	alert[3] = 0
	alert[4] = 2
	alert[5] = 2
	alert[6] = 40
	tls_conn* c = tls_connect_mem(alert, 7, c"server", cfg)
	asserts(c"tls: fatal alert must fail", c == 0)
	asserts(c"tls: alert error surfaced", tls_last_error(cfg) != 0)
	free(alert)
	free(ch)
	free(priv)
	tls_config_free(cfg)


# Unsupported suites must be rejected before processing encrypted records.
void test_unsupported_suite_rejected():
	int ch_len = 0
	char* ch = hex_decode_loose(rfc_client_hello_hex(), &ch_len)
	int priv_len = 0
	char* priv = hex_decode_loose(rfc_client_priv_hex(), &priv_len)
	tls_config* cfg = tls_config_new()
	cfg.insecure_skip_verify = 1
	cfg.test_priv = priv
	cfg.test_client_hello = ch
	cfg.test_client_hello_len = ch_len
	# RFC 8448 ServerHello negotiates TLS_AES_128_GCM_SHA256 (0x1301).
	int sb_len = 0
	char* server_bytes = tlst_build_server_bytes(0 - 1, 0, 0 - 1, &sb_len)
	server_bytes[5 + 40] = 4   # TLS_AES_128_CCM_SHA256, unsupported
	tls_conn* c = tls_connect_mem(server_bytes, sb_len, c"server", cfg)
	asserts(c"tls: unsupported suite must be rejected", c == 0)
	free(server_bytes)
	free(ch)
	free(priv)
	tls_config_free(cfg)


# ---- ClientHello construction -------------------------------------------------

# The builder must produce a well-formed ClientHello: right handshake header,
# TLS 1.3 version, our three cipher suites, and an x25519 key_share carrying
# exactly the supplied public key.
void test_client_hello_build():
	char* rnd = cast(char*, malloc(32))
	char* sid = cast(char*, malloc(32))
	char* pub = cast(char*, malloc(32))
	for i in range(32):
		rnd[i] = i
		sid[i] = 0x40 + i
		pub[i] = 0x80 + i
	int len = 0
	char* ch = tls_build_client_hello(c"example.com", rnd, sid, pub, &len)

	assert_equal(TLS_HS_CLIENT_HELLO, ch[0] & 255)
	int body = ((ch[1] & 255) << 16) | ((ch[2] & 255) << 8) | (ch[3] & 255)
	assert_equal(len - 4, body)
	# legacy_version 0x0303 at offset 4.
	assert_equal(0x0303, ((ch[4] & 255) << 8) | (ch[5] & 255))
	# The 32-byte pubkey is the last extension's key_exchange -> last 32 bytes.
	char* want = hex_encode(pub, 32)
	tlst_assert_hex(want, ch + len - 32, 32)
	free(want)
	# cipher_suites: length at 71..72, the first suite 0x1303 at 73..74.
	assert_equal(TLS_SUITE_CHACHA20_POLY1305_SHA256, ((ch[73] & 255) << 8) | (ch[74] & 255))

	free(ch)
	free(rnd)
	free(sid)
	free(pub)


# Build a ClientHello for name (0 or "") and check it carries no SNI: it is
# exactly the SNI extension (4-byte header + 5 bytes of list framing + the
# name) shorter than named_len, and its first extension is
# supported_versions instead.
void tlst_check_no_sni(char* name, char* rnd, char* sid, char* pub, int named_len):
	int len = 0
	char* ch = tls_build_client_hello(name, rnd, sid, pub, &len)
	assert_equal(named_len - (9 + strlen(c"example.com")), len)
	int body = ((ch[1] & 255) << 16) | ((ch[2] & 255) << 8) | (ch[3] & 255)
	assert_equal(len - 4, body)
	# Extensions length at 81..82, first extension type at 83..84.
	int ext_len = ((ch[81] & 255) << 8) | (ch[82] & 255)
	assert_equal(len - 83, ext_len)
	assert_equal(TLS_EXT_SUPPORTED_VERSIONS, ((ch[83] & 255) << 8) | (ch[84] & 255))
	char* want = hex_encode(pub, 32)
	tlst_assert_hex(want, ch + len - 32, 32)
	free(want)
	free(ch)


# A null or empty server_name omits the SNI extension (it used to fault in
# strlen).
void test_client_hello_without_sni():
	char* rnd = cast(char*, malloc(32))
	char* sid = cast(char*, malloc(32))
	char* pub = cast(char*, malloc(32))
	for i in range(32):
		rnd[i] = i
		sid[i] = 0x40 + i
		pub[i] = 0x80 + i
	int named_len = 0
	char* named = tls_build_client_hello(c"example.com", rnd, sid, pub, &named_len)
	assert_equal(TLS_EXT_SERVER_NAME, ((named[83] & 255) << 8) | (named[84] & 255))
	tlst_check_no_sni(0, rnd, sid, pub, named_len)
	tlst_check_no_sni(c"", rnd, sid, pub, named_len)
	free(named)
	free(rnd)
	free(sid)
	free(pub)


# tls_connect with no server name used to fault in the ClientHello builder.
# With verification on it must now fail cleanly BEFORE any I/O: fd -1 would
# otherwise surface as "send ClientHello failed", so the reason proves
# nothing was sent.
void test_connect_without_server_name_fails_closed():
	tls_config* cfg = tls_config_new()
	tls_conn* c = tls_connect(0 - 1, 0, cfg)
	asserts(c"null server_name must fail", c == 0)
	assert_strings_equal(c"tls: no server name to verify", tls_last_error(cfg))
	cfg.last_error = 0
	c = tls_connect(0 - 1, c"", cfg)
	asserts(c"empty server_name must fail", c == 0)
	assert_strings_equal(c"tls: no server name to verify", tls_last_error(cfg))
	tls_config_free(cfg)
	# No config at all (verification on by default): still no crash.
	asserts(c"null server_name, null cfg must fail", tls_connect(0 - 1, 0, 0) == 0)


# With insecure_skip_verify the missing name is allowed: the handshake gets
# past the (SNI-less) ClientHello and fails only at the dead socket.
void test_connect_without_server_name_insecure_proceeds():
	tls_config* cfg = tls_config_new()
	cfg.insecure_skip_verify = 1
	tls_conn* c = tls_connect(0 - 1, 0, cfg)
	asserts(c"dead socket still fails", c == 0)
	assert_strings_equal(c"tls: send ClientHello failed", tls_last_error(cfg))
	tls_config_free(cfg)


# OpenSSL SHA-384 signature using x509_fixtures/key_p384_pkcs8.pem over
# 64 spaces || "TLS 1.3, server CertificateVerify" || NUL || bytes 0..31.
# Fixed public vector: no OpenSSL or network dependency at test time.
void test_p384_certverify():
	int n = 0
	char* qx = hex_decode_loose(c"3954433e70c2f049a13ad46dd63421dd30cdf50ba5c4c7b3d65edc6f43ad72cbf5b08de880e3da10b28bb01cb16dbdaf", &n)
	char* qy = hex_decode_loose(c"fb390f5802d3344578c1ed3f0a745c966958b3c99233ad857286748b6693ab30b6b5e00b5a8725f3c58d6a44e628f88b", &n)
	char* sig = hex_decode_loose(c"3065023100e2eba9392e041e886cb23881b8316308b99d9680d1c97334ffd84a0c25dd6b7a82004ae7169e580806b81aade065d61b023024a62614ff4bebc31d3e2291e0070c67fe34b56e2d856b6736362221b317d1d7112ae3b5d16e38745924eb9be94bac9b", &n)
	char[32] transcript
	for i in range(32): transcript[i] = i
	x509_cert leaf
	leaf.key_type = X509_KEY_EC_P384
	leaf.ec_qx = qx
	leaf.ec_qy = qy
	assert_equal(1, tls_verify_certverify(&leaf, TLS_SIG_ECDSA_SECP384R1_SHA384, sig, n, transcript, 32))
	assert_equal(0, tls_verify_certverify(&leaf, TLS_SIG_ECDSA_SECP256R1_SHA256, sig, n, transcript, 32))
	assert_equal(0, tls_verify_certverify_role(&leaf, TLS_SIG_ECDSA_SECP384R1_SHA384, sig, n, transcript, 32, 1))
	transcript[0] ^= 1
	assert_equal(0, tls_verify_certverify(&leaf, TLS_SIG_ECDSA_SECP384R1_SHA384, sig, n, transcript, 32))
	transcript[0] ^= 1
	sig[n - 1] ^= 1
	assert_equal(0, tls_verify_certverify(&leaf, TLS_SIG_ECDSA_SECP384R1_SHA384, sig, n, transcript, 32))
	free(qx)
	free(qy)
	free(sig)


# Compare the actual AES-GCM wire record to RFC 8448 section 3, not just
# to another invocation of our own decryptor.
void test_rfc8448_encrypted_server_record():
	int n = 0
	char* flight = hex_decode_loose(rfc_flight_plain_hex(), &n)
	char[32] key
	char[12] iv
	tlst_keys_from_secret(rfc_shts_hex(), key, iv)
	int rn = 0
	char* record = tlst_enc_record(key, iv, 0, 0, flight, n, TLS_CT_HANDSHAKE, &rn)
	tlst_assert_hex(c"17030302a2d1ff334a56f5bff6594a07cc87b580233f500f45e489e7f33af35edf7869fcf40aa40aa2b8ea73f848a7ca07612ef9f945cb960b4068905123ea78b111b429ba9191cd05d2a389280f526134aadc7fc78c4b729df828b5ecf7b13bd9aefb0e57f271585b8ea9bb355c7c79020716cfb9b1183ef3ab20e37d57a6b9d7477609aee6e122a4cf51427325250c7d0e509289444c9b3a648f1d71035d2ed65b0e3cdd0cbae8bf2d0b227812cbb360987255cc744110c453baa4fcd610928d809810e4b7ed1a8fd991f06aa6248204797e36a6a73b70a2559c09ead686945ba246ab66e5edd8044b4c6de3fcf2a89441ac66272fd8fb330ef8190579b3684596c960bd596eea520a56a8d650f563aad27409960dca63d3e688611ea5e22f4415cf9538d51a200c27034272968a264ed6540c84838d89f72c24461aad6d26f59ecaba9acbbb317b66d902f4f292a36ac1b639c637ce343117b659622245317b49eeda0c6258f100d7d961ffb138647e92ea330faeea6dfa31c7a84dc3bd7e1b7a6c7178af36879018e3f252107f243d243dc7339d5684c8b0378bf30244da8c87c843f5e56eb4c5e8280a2b48052cf93b16499a66db7cca71e4599426f7d461e66f99882bd89fc50800becca62d6c74116dbd2972fda1fa80f85df881edbe5a37668936b335583b599186dc5c6918a396fa48a181d6b6fa4f9d62d513afbb992f2b992f67f8afe67f76913fa388cb5630c8ca01e0c65d11c66a1e2ac4c85977b7c7a6999bbf10dc35ae69f5515614636c0b9b68c19ed2e31c0b3b66763038ebba42f3b38edc0399f3a9f23faa63978c317fc9fa66a73f60f0504de93b5b845e275592c12335ee340bbc4fddd502784016e4b3be7ef04dda49f4b440a30cb5d2af939828fd4ae3794e44f94df5a631ede42c1719bfdabf0253fe5175be898e750edc53370d2b", record, rn)
	free(record)
	free(flight)
