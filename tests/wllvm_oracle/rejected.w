# tools/wllvm_oracle.w's own corpus: an expected-failure fixture. The
# native compiler rejects it, so there is nothing to compare.
import lib.lib


int main():
	return wo_fixture_no_such_function()
