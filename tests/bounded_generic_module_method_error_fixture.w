# An unexported method of a 'module private' file's exported struct
# does not satisfy a requirement either.
# wfixture: --streaming
# expect_fail
# expect_stderr: type 'bx_box' does not satisfy 'solid': 'bx_box_volume' is private to module 'tests.bounded_generic_methods_module'
import tests.bounded_generic_methods_module


interface solid[T]:
	int volume(T* self)


int volume_of[T: solid](T* value):
	return value.volume()


int main():
	bx_box b
	b.side = 2
	return volume_of[bx_box](&b)
# wbuild: fixture_group=interface_error_test
