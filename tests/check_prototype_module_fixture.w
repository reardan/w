# A module (no main) may prototype a body that its program's entry file
# supplies through another import, so 'w check' of the module alone
# stays clean (tests/check_prototype_program_fixture.w is the program
# case). Run by diagnostics_suite.w's translator_diagnostic_test.
int proto_supplied_elsewhere(int a);


int proto_caller():
	return proto_supplied_elsewhere(1)
