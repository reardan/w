# A --freestanding object has no runtime to print a contract report
# (docs/projects/contracts.md): a failed clause stops on 'ud2', like a
# failed bounds or division check there, unless the object defines
# __w_contract_trap itself. contract_trap_test compiles this file as an
# x64 object and looks at the code of 'guarded'.
int guarded(int n):
	requires n >= 0
	ensures result > n
	return n + 1
