# wfixture: x64
# A GPU kernel is compiled for the device: no clause (W0487).
# expect_fail
# expect_stderr: contract clauses are not allowed on a GPU kernel
# expect_stderr: contract_kernel_error_fixture.w:14:2
import lib.lib


void __w_gpu_launch_raw(char* name, int grid, int block, int* values, int count):
	return;


kernel fill(int* out, int n):
	requires n > 0
	int i = block_idx() * block_dim() + thread_idx()
	if (i < n): out[i] = i


int main(int argc, int argv):
	return 0
# wbuild: fixture_group=contract_error_test
