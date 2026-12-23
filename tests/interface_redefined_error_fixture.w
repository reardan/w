# An interface is declared once; the note names the first declaration.
# expect_fail
# expect_stderr: interface 'shape' redefined
# expect_stderr: interface_redefined_error_fixture.w:5:11: previous declaration of interface 'shape' is here
interface shape[T]:
	int area(T* self)


interface shape[U]:
	int area(U* self)


int main():
	return 0
# wbuild: fixture_group=interface_error_test
