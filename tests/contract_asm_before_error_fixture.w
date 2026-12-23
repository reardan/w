# ... and before them (W0485).
# expect_fail
# expect_stderr: contract clauses are not allowed on asm function 'sub2'
# reject_stderr: an asm block must open a function body
int sub2(int a, int b):
	requires a >= b
	asm x86:
		"mov eax,[esp+8]"
		"sub eax,[esp+4]"
		"ret"
	return a - b


int main(int argc, int argv):
	return sub2(3, 3)
# wbuild: fixture_group=contract_error_test
