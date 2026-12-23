# Contract clauses are not allowed on a function with asm blocks
# (W0485): the asm body would never run them. After the blocks ...
# expect_fail
# expect_stderr: contract clauses are not allowed on asm function 'sub2'
# expect_stderr: contract_asm_error_fixture.w:15:2
int sub2(int a, int b):
	asm x86:
		"mov eax,[esp+8]"
		"sub eax,[esp+4]"
		"ret"
	asm x64:
		"mov rax,[rsp+16]"
		"sub rax,[rsp+8]"
		"ret"
	requires a >= b
	return a - b


int main(int argc, int argv):
	return sub2(3, 3)
# wbuild: fixture_group=contract_error_test
