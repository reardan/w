# Packed SSE/SSE2 encodings of libs/asm/x86_encode.w (asm_enc_packed, the
# instruction set of the buffer kernels in docs/projects/simd.md): each
# line of the text assembler's Intel syntax parses and encodes to the
# exact bytes the GNU assembler produces (`as --64` / `as --32` with
# `.intel_syntax noprefix`, read back with objdump), and operand shapes
# the instructions lack are refused without writing a byte.
# wbuild: x64
import lib.lib
import lib.assert
import libs.asm.insn
import libs.asm.text
import libs.asm.x86_encode


int sse_hexval(int c):
	if ((c >= '0') && (c <= '9')): return c - '0'
	if ((c >= 'a') && (c <= 'f')): return c - 'a' + 10
	return 0 - 1


# Parse "66 0f 58 ca" into bytes; returns the count, bytes into out.
int sse_hexbytes(char* s, char* out):
	int i = 0
	int n = 0
	while (s[i] != 0):
		if (s[i] == ' '): i = i + 1
		else:
			out[n] = (sse_hexval(s[i]) << 4) | sse_hexval(s[i + 1])
			n = n + 1
			i = i + 2
	return n


int sse_rows


void sse_is(int arch, char* line, char* want):
	asm_insn insn
	asserts(line, asm_x86_parse(line, arch, &insn))
	asm_buffer* b = asm_buffer_new()
	int n = asm_x86_encode(b, &insn)
	asserts(line, n > 0)
	char* expected = cast(char*, malloc(32))
	int en = sse_hexbytes(want, expected)
	asserts(line, n == en)
	asserts(line, b.length == en)
	for i in range(en):
		asserts(line, (b.data[i] & 255) == (expected[i] & 255))
	free(expected)
	asm_buffer_free(b)
	sse_rows = sse_rows + 1


# An operand shape the instruction does not have: the encoder reports
# failure and leaves the buffer empty.
void sse_rejects(int arch, char* line):
	asm_insn insn
	asserts(line, asm_x86_parse(line, arch, &insn))
	asm_buffer* b = asm_buffer_new()
	int n = asm_x86_encode(b, &insn)
	asserts(line, n <= 0)
	asserts(line, b.length == 0)
	asm_buffer_free(b)


void test_packed_encodings():
	sse_is(ASM_ARCH_X64, c"addps xmm1,xmm2", c"0f 58 ca")
	sse_is(ASM_ARCH_X64, c"addpd xmm1,xmm2", c"66 0f 58 ca")
	sse_is(ASM_ARCH_X64, c"addss xmm1,xmm2", c"f3 0f 58 ca")
	sse_is(ASM_ARCH_X64, c"addsd xmm1,xmm2", c"f2 0f 58 ca")
	sse_is(ASM_ARCH_X64, c"mulps xmm1,xmm2", c"0f 59 ca")
	sse_is(ASM_ARCH_X64, c"mulpd xmm1,xmm2", c"66 0f 59 ca")
	sse_is(ASM_ARCH_X64, c"mulss xmm1,xmm2", c"f3 0f 59 ca")
	sse_is(ASM_ARCH_X64, c"mulsd xmm1,xmm2", c"f2 0f 59 ca")
	sse_is(ASM_ARCH_X64, c"subps xmm1,xmm2", c"0f 5c ca")
	sse_is(ASM_ARCH_X64, c"subpd xmm1,xmm2", c"66 0f 5c ca")
	sse_is(ASM_ARCH_X64, c"subss xmm1,xmm2", c"f3 0f 5c ca")
	sse_is(ASM_ARCH_X64, c"subsd xmm1,xmm2", c"f2 0f 5c ca")
	sse_is(ASM_ARCH_X64, c"minps xmm1,xmm2", c"0f 5d ca")
	sse_is(ASM_ARCH_X64, c"minpd xmm1,xmm2", c"66 0f 5d ca")
	sse_is(ASM_ARCH_X64, c"minss xmm1,xmm2", c"f3 0f 5d ca")
	sse_is(ASM_ARCH_X64, c"minsd xmm1,xmm2", c"f2 0f 5d ca")
	sse_is(ASM_ARCH_X64, c"divps xmm1,xmm2", c"0f 5e ca")
	sse_is(ASM_ARCH_X64, c"divpd xmm1,xmm2", c"66 0f 5e ca")
	sse_is(ASM_ARCH_X64, c"divss xmm1,xmm2", c"f3 0f 5e ca")
	sse_is(ASM_ARCH_X64, c"divsd xmm1,xmm2", c"f2 0f 5e ca")
	sse_is(ASM_ARCH_X64, c"maxps xmm1,xmm2", c"0f 5f ca")
	sse_is(ASM_ARCH_X64, c"maxpd xmm1,xmm2", c"66 0f 5f ca")
	sse_is(ASM_ARCH_X64, c"maxss xmm1,xmm2", c"f3 0f 5f ca")
	sse_is(ASM_ARCH_X64, c"maxsd xmm1,xmm2", c"f2 0f 5f ca")
	sse_is(ASM_ARCH_X64, c"sqrtps xmm1,xmm2", c"0f 51 ca")
	sse_is(ASM_ARCH_X64, c"sqrtpd xmm1,xmm2", c"66 0f 51 ca")
	sse_is(ASM_ARCH_X64, c"sqrtss xmm1,xmm2", c"f3 0f 51 ca")
	sse_is(ASM_ARCH_X64, c"sqrtsd xmm1,xmm2", c"f2 0f 51 ca")
	sse_is(ASM_ARCH_X64, c"andps xmm3,xmm4", c"0f 54 dc")
	sse_is(ASM_ARCH_X64, c"andpd xmm3,xmm4", c"66 0f 54 dc")
	sse_is(ASM_ARCH_X64, c"andnps xmm3,xmm4", c"0f 55 dc")
	sse_is(ASM_ARCH_X64, c"andnpd xmm3,xmm4", c"66 0f 55 dc")
	sse_is(ASM_ARCH_X64, c"orps xmm3,xmm4", c"0f 56 dc")
	sse_is(ASM_ARCH_X64, c"orpd xmm3,xmm4", c"66 0f 56 dc")
	sse_is(ASM_ARCH_X64, c"xorps xmm3,xmm4", c"0f 57 dc")
	sse_is(ASM_ARCH_X64, c"xorpd xmm3,xmm4", c"66 0f 57 dc")
	sse_is(ASM_ARCH_X64, c"unpcklps xmm3,xmm4", c"0f 14 dc")
	sse_is(ASM_ARCH_X64, c"unpcklpd xmm3,xmm4", c"66 0f 14 dc")
	sse_is(ASM_ARCH_X64, c"unpckhps xmm3,xmm4", c"0f 15 dc")
	sse_is(ASM_ARCH_X64, c"unpckhpd xmm3,xmm4", c"66 0f 15 dc")
	sse_is(ASM_ARCH_X64, c"addps xmm0,[rdi]", c"0f 58 07")
	sse_is(ASM_ARCH_X64, c"mulps xmm9,xmm10", c"45 0f 59 ca")
	sse_is(ASM_ARCH_X64, c"mulps xmm2,[rsi+rcx*4]", c"0f 59 14 8e")
	sse_is(ASM_ARCH_X64, c"addpd xmm8,[r9+r10*8+0x40]", c"66 47 0f 58 44 d1 40")
	sse_is(ASM_ARCH_X64, c"minss xmm0,[rsp+8]", c"f3 0f 5d 44 24 08")
	sse_is(ASM_ARCH_X64, c"maxsd xmm15,xmm0", c"f2 44 0f 5f f8")
	sse_is(ASM_ARCH_X64, c"cmpps xmm0,xmm1,0", c"0f c2 c1 00")
	sse_is(ASM_ARCH_X64, c"cmppd xmm2,xmm3,3", c"66 0f c2 d3 03")
	sse_is(ASM_ARCH_X64, c"cmpss xmm4,xmm5,1", c"f3 0f c2 e5 01")
	sse_is(ASM_ARCH_X64, c"cmpsd xmm6,xmm7,2", c"f2 0f c2 f7 02")
	sse_is(ASM_ARCH_X64, c"cmpps xmm1,[rdi+0x10],4", c"0f c2 4f 10 04")
	sse_is(ASM_ARCH_X64, c"shufps xmm0,xmm0,0", c"0f c6 c0 00")
	sse_is(ASM_ARCH_X64, c"shufps xmm1,xmm2,0x4e", c"0f c6 ca 4e")
	sse_is(ASM_ARCH_X64, c"shufpd xmm1,xmm1,1", c"66 0f c6 c9 01")
	sse_is(ASM_ARCH_X64, c"movups xmm0,[rdi]", c"0f 10 07")
	sse_is(ASM_ARCH_X64, c"movups [rdi],xmm0", c"0f 11 07")
	sse_is(ASM_ARCH_X64, c"movups xmm1,xmm2", c"0f 10 ca")
	sse_is(ASM_ARCH_X64, c"movupd xmm3,[rsi+rcx*8]", c"66 0f 10 1c ce")
	sse_is(ASM_ARCH_X64, c"movupd [rdx+rcx*8],xmm3", c"66 0f 11 1c ca")
	sse_is(ASM_ARCH_X64, c"movaps xmm0,xmm1", c"0f 28 c1")
	sse_is(ASM_ARCH_X64, c"movaps xmm12,[rsp]", c"44 0f 28 24 24")
	sse_is(ASM_ARCH_X64, c"movaps [rsp+0x10],xmm12", c"44 0f 29 64 24 10")
	sse_is(ASM_ARCH_X64, c"movapd xmm5,xmm6", c"66 0f 28 ee")
	sse_is(ASM_ARCH_X64, c"movapd [rdi],xmm5", c"66 0f 29 2f")
	sse_is(ASM_ARCH_X64, c"movmskps eax,xmm0", c"0f 50 c0")
	sse_is(ASM_ARCH_X64, c"movmskpd ecx,xmm1", c"66 0f 50 c9")
	sse_is(ASM_ARCH_X64, c"pmovmskb eax,xmm2", c"66 0f d7 c2")
	sse_is(ASM_ARCH_X64, c"pmovmskb r8d,xmm9", c"66 45 0f d7 c1")
	sse_is(ASM_ARCH_X64, c"rsqrtps xmm0,xmm1", c"0f 52 c1")
	sse_is(ASM_ARCH_X64, c"rcpps xmm0,xmm1", c"0f 53 c1")
	sse_is(ASM_ARCH_X64, c"movhlps xmm1,xmm0", c"0f 12 c8")
	sse_is(ASM_ARCH_X64, c"movlhps xmm0,xmm1", c"0f 16 c1")
	sse_is(ASM_ARCH_X64, c"cvtdq2ps xmm0,xmm1", c"0f 5b c1")
	sse_is(ASM_ARCH_X64, c"cvtps2dq xmm0,xmm1", c"66 0f 5b c1")
	sse_is(ASM_ARCH_X64, c"cvttps2dq xmm0,[rdi]", c"f3 0f 5b 07")
	sse_is(ASM_ARCH_X64, c"cvtps2pd xmm0,xmm1", c"0f 5a c1")
	sse_is(ASM_ARCH_X64, c"cvtpd2ps xmm0,xmm1", c"66 0f 5a c1")
	sse_is(ASM_ARCH_X64, c"cvtdq2pd xmm0,xmm1", c"f3 0f e6 c1")
	sse_is(ASM_ARCH_X64, c"movdqa xmm0,xmm1", c"66 0f 6f c1")
	sse_is(ASM_ARCH_X64, c"movdqa xmm0,[rdi]", c"66 0f 6f 07")
	sse_is(ASM_ARCH_X64, c"movdqa [rdi],xmm0", c"66 0f 7f 07")
	sse_is(ASM_ARCH_X64, c"movdqu xmm0,[rdi+rcx]", c"f3 0f 6f 04 0f")
	sse_is(ASM_ARCH_X64, c"movdqu [rdi+rcx],xmm0", c"f3 0f 7f 04 0f")
	sse_is(ASM_ARCH_X64, c"movdqu xmm8,[r8]", c"f3 45 0f 6f 00")
	sse_is(ASM_ARCH_X64, c"pshufd xmm0,xmm0,0", c"66 0f 70 c0 00")
	sse_is(ASM_ARCH_X64, c"pshufd xmm1,xmm0,0x4e", c"66 0f 70 c8 4e")
	sse_is(ASM_ARCH_X64, c"pshuflw xmm0,xmm0,0", c"f2 0f 70 c0 00")
	sse_is(ASM_ARCH_X64, c"pshufhw xmm0,xmm1,0x1b", c"f3 0f 70 c1 1b")
	sse_is(ASM_ARCH_X64, c"punpcklbw xmm1,xmm2", c"66 0f 60 ca")
	sse_is(ASM_ARCH_X64, c"punpcklwd xmm1,xmm2", c"66 0f 61 ca")
	sse_is(ASM_ARCH_X64, c"punpckldq xmm1,xmm2", c"66 0f 62 ca")
	sse_is(ASM_ARCH_X64, c"packsswb xmm1,xmm2", c"66 0f 63 ca")
	sse_is(ASM_ARCH_X64, c"pcmpgtb xmm1,xmm2", c"66 0f 64 ca")
	sse_is(ASM_ARCH_X64, c"pcmpgtw xmm1,xmm2", c"66 0f 65 ca")
	sse_is(ASM_ARCH_X64, c"pcmpgtd xmm1,xmm2", c"66 0f 66 ca")
	sse_is(ASM_ARCH_X64, c"packuswb xmm1,xmm2", c"66 0f 67 ca")
	sse_is(ASM_ARCH_X64, c"punpckhbw xmm1,xmm2", c"66 0f 68 ca")
	sse_is(ASM_ARCH_X64, c"punpckhwd xmm1,xmm2", c"66 0f 69 ca")
	sse_is(ASM_ARCH_X64, c"punpckhdq xmm1,xmm2", c"66 0f 6a ca")
	sse_is(ASM_ARCH_X64, c"packssdw xmm1,xmm2", c"66 0f 6b ca")
	sse_is(ASM_ARCH_X64, c"punpcklqdq xmm1,xmm2", c"66 0f 6c ca")
	sse_is(ASM_ARCH_X64, c"punpckhqdq xmm1,xmm2", c"66 0f 6d ca")
	sse_is(ASM_ARCH_X64, c"pcmpeqb xmm1,xmm2", c"66 0f 74 ca")
	sse_is(ASM_ARCH_X64, c"pcmpeqw xmm1,xmm2", c"66 0f 75 ca")
	sse_is(ASM_ARCH_X64, c"pcmpeqd xmm1,xmm2", c"66 0f 76 ca")
	sse_is(ASM_ARCH_X64, c"paddq xmm1,xmm2", c"66 0f d4 ca")
	sse_is(ASM_ARCH_X64, c"pmullw xmm1,xmm2", c"66 0f d5 ca")
	sse_is(ASM_ARCH_X64, c"psubusb xmm1,xmm2", c"66 0f d8 ca")
	sse_is(ASM_ARCH_X64, c"psubusw xmm1,xmm2", c"66 0f d9 ca")
	sse_is(ASM_ARCH_X64, c"pminub xmm1,xmm2", c"66 0f da ca")
	sse_is(ASM_ARCH_X64, c"pand xmm1,xmm2", c"66 0f db ca")
	sse_is(ASM_ARCH_X64, c"paddusb xmm1,xmm2", c"66 0f dc ca")
	sse_is(ASM_ARCH_X64, c"paddusw xmm1,xmm2", c"66 0f dd ca")
	sse_is(ASM_ARCH_X64, c"pmaxub xmm1,xmm2", c"66 0f de ca")
	sse_is(ASM_ARCH_X64, c"pandn xmm1,xmm2", c"66 0f df ca")
	sse_is(ASM_ARCH_X64, c"pavgb xmm1,xmm2", c"66 0f e0 ca")
	sse_is(ASM_ARCH_X64, c"pavgw xmm1,xmm2", c"66 0f e3 ca")
	sse_is(ASM_ARCH_X64, c"pmulhuw xmm1,xmm2", c"66 0f e4 ca")
	sse_is(ASM_ARCH_X64, c"pmulhw xmm1,xmm2", c"66 0f e5 ca")
	sse_is(ASM_ARCH_X64, c"psubsb xmm1,xmm2", c"66 0f e8 ca")
	sse_is(ASM_ARCH_X64, c"psubsw xmm1,xmm2", c"66 0f e9 ca")
	sse_is(ASM_ARCH_X64, c"pminsw xmm1,xmm2", c"66 0f ea ca")
	sse_is(ASM_ARCH_X64, c"por xmm1,xmm2", c"66 0f eb ca")
	sse_is(ASM_ARCH_X64, c"paddsb xmm1,xmm2", c"66 0f ec ca")
	sse_is(ASM_ARCH_X64, c"paddsw xmm1,xmm2", c"66 0f ed ca")
	sse_is(ASM_ARCH_X64, c"pmaxsw xmm1,xmm2", c"66 0f ee ca")
	sse_is(ASM_ARCH_X64, c"pxor xmm1,xmm2", c"66 0f ef ca")
	sse_is(ASM_ARCH_X64, c"pmuludq xmm1,xmm2", c"66 0f f4 ca")
	sse_is(ASM_ARCH_X64, c"pmaddwd xmm1,xmm2", c"66 0f f5 ca")
	sse_is(ASM_ARCH_X64, c"psadbw xmm1,xmm2", c"66 0f f6 ca")
	sse_is(ASM_ARCH_X64, c"psubb xmm1,xmm2", c"66 0f f8 ca")
	sse_is(ASM_ARCH_X64, c"psubw xmm1,xmm2", c"66 0f f9 ca")
	sse_is(ASM_ARCH_X64, c"psubd xmm1,xmm2", c"66 0f fa ca")
	sse_is(ASM_ARCH_X64, c"psubq xmm1,xmm2", c"66 0f fb ca")
	sse_is(ASM_ARCH_X64, c"paddb xmm1,xmm2", c"66 0f fc ca")
	sse_is(ASM_ARCH_X64, c"paddw xmm1,xmm2", c"66 0f fd ca")
	sse_is(ASM_ARCH_X64, c"paddd xmm1,xmm2", c"66 0f fe ca")
	sse_is(ASM_ARCH_X64, c"pcmpeqb xmm1,[rdi+rcx]", c"66 0f 74 0c 0f")
	sse_is(ASM_ARCH_X64, c"pxor xmm10,xmm11", c"66 45 0f ef d3")
	sse_is(ASM_ARCH_X64, c"paddd xmm0,[rsi+rdx*4+8]", c"66 0f fe 44 96 08")
	sse_is(ASM_ARCH_X64, c"psrlw xmm1,xmm2", c"66 0f d1 ca")
	sse_is(ASM_ARCH_X64, c"psrlw xmm1,3", c"66 0f 71 d1 03")
	sse_is(ASM_ARCH_X64, c"psrld xmm1,xmm2", c"66 0f d2 ca")
	sse_is(ASM_ARCH_X64, c"psrld xmm1,3", c"66 0f 72 d1 03")
	sse_is(ASM_ARCH_X64, c"psrlq xmm1,xmm2", c"66 0f d3 ca")
	sse_is(ASM_ARCH_X64, c"psrlq xmm1,3", c"66 0f 73 d1 03")
	sse_is(ASM_ARCH_X64, c"psraw xmm1,xmm2", c"66 0f e1 ca")
	sse_is(ASM_ARCH_X64, c"psraw xmm1,3", c"66 0f 71 e1 03")
	sse_is(ASM_ARCH_X64, c"psrad xmm1,xmm2", c"66 0f e2 ca")
	sse_is(ASM_ARCH_X64, c"psrad xmm1,3", c"66 0f 72 e1 03")
	sse_is(ASM_ARCH_X64, c"psllw xmm1,xmm2", c"66 0f f1 ca")
	sse_is(ASM_ARCH_X64, c"psllw xmm1,3", c"66 0f 71 f1 03")
	sse_is(ASM_ARCH_X64, c"pslld xmm1,xmm2", c"66 0f f2 ca")
	sse_is(ASM_ARCH_X64, c"pslld xmm1,3", c"66 0f 72 f1 03")
	sse_is(ASM_ARCH_X64, c"psllq xmm1,xmm2", c"66 0f f3 ca")
	sse_is(ASM_ARCH_X64, c"psllq xmm1,3", c"66 0f 73 f1 03")
	sse_is(ASM_ARCH_X64, c"psrldq xmm1,8", c"66 0f 73 d9 08")
	sse_is(ASM_ARCH_X64, c"pslldq xmm9,4", c"66 41 0f 73 f9 04")
	sse_is(ASM_ARCH_X64, c"psrlq xmm8,32", c"66 41 0f 73 d0 20")
	sse_is(ASM_ARCH_X64, c"psllw xmm0,[rdi]", c"66 0f f1 07")
	sse_is(ASM_ARCH_X86, c"addps xmm0,[eax]", c"0f 58 00")
	sse_is(ASM_ARCH_X86, c"mulps xmm1,[esi+ecx*4]", c"0f 59 0c 8e")
	sse_is(ASM_ARCH_X86, c"movups xmm0,[esp+4]", c"0f 10 44 24 04")
	sse_is(ASM_ARCH_X86, c"movups [edx+ecx*4],xmm0", c"0f 11 04 8a")
	sse_is(ASM_ARCH_X86, c"pcmpeqb xmm1,[edi]", c"66 0f 74 0f")
	sse_is(ASM_ARCH_X86, c"pmovmskb eax,xmm1", c"66 0f d7 c1")
	sse_is(ASM_ARCH_X86, c"pshufd xmm0,xmm0,0", c"66 0f 70 c0 00")
	sse_is(ASM_ARCH_X86, c"movdqu xmm7,[ebx+8]", c"f3 0f 6f 7b 08")
	sse_is(ASM_ARCH_X86, c"psrldq xmm1,8", c"66 0f 73 d9 08")
	sse_is(ASM_ARCH_X86, c"shufps xmm0,xmm0,0", c"0f c6 c0 00")
	sse_is(ASM_ARCH_X86, c"movmskps edx,xmm3", c"0f 50 d3")
	assert_equal(171, sse_rows)


void test_rejected_shapes():
	sse_rejects(ASM_ARCH_X64, c"addps xmm0,eax")
	sse_rejects(ASM_ARCH_X64, c"addps eax,xmm0")
	sse_rejects(ASM_ARCH_X64, c"addps [rdi],xmm0")
	sse_rejects(ASM_ARCH_X64, c"addps xmm0,xmm1,3")
	sse_rejects(ASM_ARCH_X64, c"shufps xmm0,xmm1")
	sse_rejects(ASM_ARCH_X64, c"pshufd xmm0,xmm1")
	sse_rejects(ASM_ARCH_X64, c"pmovmskb xmm0,xmm1")
	sse_rejects(ASM_ARCH_X64, c"pmovmskb rax,xmm1")
	sse_rejects(ASM_ARCH_X64, c"movmskps eax,[rdi]")
	sse_rejects(ASM_ARCH_X64, c"psrldq xmm0,xmm1")
	sse_rejects(ASM_ARCH_X64, c"psrlw eax,3")
	sse_rejects(ASM_ARCH_X64, c"psrlw xmm0,eax")
	sse_rejects(ASM_ARCH_X64, c"andss xmm0,xmm1")
	sse_rejects(ASM_ARCH_X64, c"movupd [rdi],[rsi]")
	sse_rejects(ASM_ARCH_X64, c"addps xmm16,xmm0")
	# 32-bit x86 has xmm0..xmm7 only.
	sse_rejects(ASM_ARCH_X86, c"addps xmm8,xmm0")
	sse_rejects(ASM_ARCH_X86, c"pxor xmm0,xmm9")
	sse_rejects(ASM_ARCH_X86, c"psllq xmm12,3")


int main():
	test_packed_encodings()
	test_rejected_shapes()
	return 0
