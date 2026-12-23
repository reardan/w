# Imported by tests/bounded_generic_module_error_fixture.w: a 'module
# private' file whose exported generic is bounded by an interface it
# does not export (docs/projects/bounded_generics.md).
import lib.lib
module private


interface bm_detail[T]:
	int area(T* self)


export interface bm_open[T]:
	int area(T* self)


export int bm_once[T: bm_detail](T* a):
	return 1


export int bm_twice[T: bm_open](T* a):
	return 2
