# Imported by tests/bounded_generic_module_method_error_fixture.w and
# tests/bounded_generic_test.w: a 'module private' file that exports a
# struct and one of its two methods. The exported method satisfies a
# requirement; the one the file keeps does not, because a generic's body
# is compiled outside the module (docs/projects/bounded_generics.md).
import lib.lib
module private


export struct bx_box:
	int side


export int bx_box_area(bx_box* self):
	return self.side * self.side


int bx_box_volume(bx_box* self):
	return self.side * self.side * self.side
