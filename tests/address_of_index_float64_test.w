# The float64 shape of tests/address_of_index_test.w: '(c ? &a : &b)[0]'
# on float64 parameters indexed bytes of an untyped address and returned
# 0 for mx(2.5, 1.0); the conditional now keeps the arms' float64 type.
# float64 needs a 64-bit target, so both front ends compile it for x64.
# wbuild: target=address_of_index_float64_test tag=tests dep=wv2
# wbuild: step="bin/wv2 --strict x64 tests/address_of_index_float64_test.w -o bin/address_of_index_float64_test"
# wbuild: step="bin/address_of_index_float64_test"
# wbuild: step="bin/wv2 --strict --streaming x64 tests/address_of_index_float64_test.w -o bin/address_of_index_float64_streaming"
# wbuild: step="bin/address_of_index_float64_streaming"
import lib.assert


float64 aoi_mx(float64 a, float64 b):
	return ((a > b) ? &a : &b)[0]


int main():
	assert_equal(25, cast(int, aoi_mx(2.5, 1.0) * 10.0))
	assert_equal(35, cast(int, aoi_mx(1.0, 3.5) * 10.0))
	float64 v = 6.25
	assert_equal(625, cast(int, (&v)[0] * 100.0))
	return 0
