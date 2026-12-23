/*
Fixed-size bitset over int words (#249).

Bits are stored 32 per word — the masked-32-bit-word convention
(lib/sha256.w): only each word's low 32 bits carry bit-set state, on
every target, so popcount()/ctz() (grammar/bit_builtin.w) see whole
words and the serialized form is identical on 32- and 64-bit targets.
Bit i lives in word i >> 5 at position i & 31.

Imported explicitly by consumers — this file is not in the seed's
import closure, so it is free to use the bit intrinsics and 0b binary
literals.

Preconditions are 'requires' clauses (docs/projects/contracts.md): a
bit index must be in [0, size), and the word-wise combiners
(and/or/xor/andnot) require both operands to have the same size. Apart
from construction and bitset_free every function is @pure.

serialize writes 4 bytes of little-endian bit count followed by each
word as 4 little-endian bytes; deserialize reconstructs an equal bitset
from that buffer.
*/
import lib.lib
import lib.assert


struct bitset:
	int size    # number of addressable bits
	int words   # number of 32-bit payload words in data
	int* data


# 0xffffffff as this target represents a masked 32-bit word
int bitset_mask32(): # overflow: wrap (2^32 - 1 wraps to -1 in a 32-bit word)
	int h = 1 << 16
	return h * h - 1


@no_io
@must_use("the result is the only pointer to the allocation")
bitset* bitset_new(int size):
	requires size >= 0
	ensures result.size == size
	bitset* b = new bitset()
	b.size = size
	b.words = (size + 31) >> 5
	int alloc_words = b.words
	if (alloc_words < 1): alloc_words = 1
	b.data = cast(int*, malloc(alloc_words * __word_size__))
	int i = 0
	while (i < b.words):
		b.data[i] = 0
		i = i + 1
	return b


@no_io
void bitset_free(bitset* b):
	free(b.data)
	free(b)


@pure
void bitset_set(bitset* b, int index):
	requires index >= 0
	requires index < b.size
	b.data[index >> 5] = b.data[index >> 5] | (1 << (index & 31))


@pure
void bitset_clear(bitset* b, int index):
	requires index >= 0
	requires index < b.size
	b.data[index >> 5] = b.data[index >> 5] & ((1 << (index & 31)) ^ bitset_mask32())


@pure
void bitset_toggle(bitset* b, int index):
	requires index >= 0
	requires index < b.size
	b.data[index >> 5] = b.data[index >> 5] ^ (1 << (index & 31))


@pure
int bitset_get(bitset* b, int index):
	requires index >= 0
	requires index < b.size
	return shr(b.data[index >> 5], index & 31) & 1


# b = b & other, word-wise
@pure
void bitset_and(bitset* b, bitset* other):
	requires b.size == other.size
	int i = 0
	while (i < b.words):
		b.data[i] = b.data[i] & other.data[i]
		i = i + 1


# b = b | other, word-wise
@pure
void bitset_or(bitset* b, bitset* other):
	requires b.size == other.size
	int i = 0
	while (i < b.words):
		b.data[i] = b.data[i] | other.data[i]
		i = i + 1


# b = b ^ other, word-wise
@pure
void bitset_xor(bitset* b, bitset* other):
	requires b.size == other.size
	int i = 0
	while (i < b.words):
		b.data[i] = b.data[i] ^ other.data[i]
		i = i + 1


# b = b & ~other, word-wise: clears every bit that is set in other
@pure
void bitset_andnot(bitset* b, bitset* other):
	requires b.size == other.size
	int i = 0
	while (i < b.words):
		b.data[i] = b.data[i] & (other.data[i] ^ bitset_mask32())
		i = i + 1


# Number of set bits
@pure
int bitset_count(bitset* b):
	ensures result >= 0
	ensures result <= b.words * 32
	int total = 0
	int i = 0
	while (i < b.words):
		total = total + popcount(b.data[i])
		i = i + 1
	return total


# Index of the first set bit at or after 'from'; -1 when there is none.
# Iterate all set bits with:
#   int i = bitset_next_set_bit(b, 0)
#   while (i >= 0):
#       ...
#       i = bitset_next_set_bit(b, i + 1)
@pure
int bitset_next_set_bit(bitset* b, int from):
	ensures result >= -1
	if (from < 0): from = 0
	int w = from >> 5
	int bit = from & 31
	while (w < b.words):
		# drop the bits below 'from' in the first word, then ctz finds
		# the lowest survivor
		int word = shr(b.data[w], bit) << bit
		if (word != 0): return (w << 5) + ctz(word)
		w = w + 1
		bit = 0
	return -1


void bitset_put_le32(char* p, int v):
	p[0] = v & 255
	p[1] = (v >> 8) & 255
	p[2] = (v >> 16) & 255
	p[3] = (v >> 24) & 255


int bitset_read_le32(char* p):
	return (p[0] & 255) | ((p[1] & 255) << 8) | ((p[2] & 255) << 16) | ((p[3] & 255) << 24)


# Bytes bitset_serialize writes for b: 4 for the bit count plus 4 per word
@pure
int bitset_serialized_size(bitset* b):
	return 4 + b.words * 4


@pure
void bitset_serialize(bitset* b, char* buffer):
	bitset_put_le32(buffer, b.size)
	int i = 0
	while (i < b.words):
		bitset_put_le32(buffer + 4 + i * 4, b.data[i])
		i = i + 1


@no_io
bitset* bitset_deserialize(char* buffer):
	int size = bitset_read_le32(buffer)
	assert1(size >= 0)
	bitset* b = bitset_new(size)
	int i = 0
	while (i < b.words):
		b.data[i] = bitset_read_le32(buffer + 4 + i * 4)
		i = i + 1
	return b
