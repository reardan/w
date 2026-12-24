# lib/interfaces.w: the shared interfaces, as bounds of generics over
# built-in types and over a struct that provides them with operator
# definitions and a method. Every generic here has all its parameters
# bounded, so each body is also checked against its bounds alone
# (docs/projects/bounded_generics.md, units 5 and 6).
# wbuild: x64
# wbuild: step="bin/wv2 x64 --strict --streaming tests/interfaces_test.w -o bin/interfaces_streaming_64_test"
# wbuild: step="bin/interfaces_streaming_64_test"
# wbuild: step="bin/wv2 check --json tests/interfaces_test.w" reject_stdout="severity"
import lib.testing
import lib.interfaces
import lib.ndarray


struct it_money:
	int cents


bool operator<(it_money a, it_money b):
	return a.cents < b.cents


bool operator==(it_money a, it_money b):
	return a.cents == b.cents


it_money operator+(it_money a, it_money b):
	it_money sum
	sum.cents = a.cents + b.cents
	return sum


it_money operator-(it_money a, it_money b):
	it_money rest
	rest.cents = a.cents - b.cents
	return rest


it_money operator*(it_money a, it_money b):
	it_money product
	product.cents = a.cents * b.cents
	return product


it_money operator/(it_money a, it_money b):
	it_money quotient
	quotient.cents = a.cents / b.cents
	return quotient


int it_money_hash(it_money* self):
	return self.cents * 31 + 7


T it_largest[T: ordered](T* values, int count):
	T best = values[0]
	for i in range(1, count):
		if (values[i] > best): best = values[i]
	return best


int it_count[T: equatable](T* values, int count, T wanted):
	int found = 0
	for i in range(count):
		if (values[i] == wanted): found = found + 1
		if (values[i] != wanted): found = found + 0
	return found


T it_span[T: additive + ordered](T* values, int count):
	T low = values[0]
	T high = values[0]
	for i in range(1, count):
		if (values[i] < low): low = values[i]
		if (values[i] > high): high = values[i]
	return high - low + (low - low)


T it_mean_of_squares[T: numeric](T* values, int count, T divisor):
	T total = values[0] * values[0]
	for i in range(1, count):
		total = total + values[i] * values[i]
	return total / divisor - (divisor - divisor)


int it_bucket[K: hashable + equatable](K* key, int buckets):
	int h = key.hash() % buckets
	if (h < 0): return 0 - h
	return h


void test_ordered():
	int[3] numbers
	numbers[0] = 4
	numbers[1] = 9
	numbers[2] = 2
	assert_equal(9, it_largest[int](&numbers[0], 3))
	char[3] letters
	letters[0] = 'b'
	letters[1] = 'z'
	letters[2] = 'a'
	assert_equal('z', it_largest[char](&letters[0], 3))
	float[2] reals
	reals[0] = 1.5
	reals[1] = 0.25
	assert1(it_largest[float](&reals[0], 2) == 1.5)
	it_money[2] purse
	purse[0].cents = 125
	purse[1].cents = 250
	assert_equal(250, it_largest[it_money](&purse[0], 2).cents)


void test_equatable():
	int[4] numbers
	numbers[0] = 3
	numbers[1] = 5
	numbers[2] = 3
	numbers[3] = 3
	assert_equal(3, it_count[int](&numbers[0], 4, 3))
	char*[2] names
	names[0] = c"left"
	names[1] = names[0]
	assert_equal(2, it_count[char*](&names[0], 2, names[0]))
	it_money[2] purse
	purse[0].cents = 125
	purse[1].cents = 250
	assert_equal(1, it_count[it_money](&purse[0], 2, purse[1]))


void test_additive_and_numeric():
	int[3] numbers
	numbers[0] = 4
	numbers[1] = 9
	numbers[2] = 2
	assert_equal(7, it_span[int](&numbers[0], 3))
	assert_equal(50, it_mean_of_squares[int](&numbers[0], 3, 2))
	float[2] reals
	reals[0] = 1.5
	reals[1] = 0.5
	assert1(it_span[float](&reals[0], 2) == 1.0)
	assert1(it_mean_of_squares[float](&reals[0], 2, 2.0) == 1.25)
	it_money[2] purse
	purse[0].cents = 125
	purse[1].cents = 250
	assert_equal(125, it_span[it_money](&purse[0], 2).cents)
	it_money two
	two.cents = 2
	assert_equal(39062, it_mean_of_squares[it_money](&purse[0], 2, two).cents)


void test_hashable():
	it_money price
	price.cents = 3
	assert_equal(100 % 16, it_bucket[it_money](&price, 16))


# lib/ndarray.w bounds the element type of its sum by 'additive'.
void test_library_bound():
	ndf values = ndf_new1(3)
	values.data[0] = 1.5
	values.data[1] = 2.0
	values.data[2] = 0.5
	assert1(ndf_sum(&values) == 4.0)
