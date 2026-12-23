# Interface declarations (docs/projects/bounded_generics.md, rust_gap_plan
# B3): 'interface NAME[T]:' with one requirement prototype per body
# line. A declaration emits no code and declares no symbol or type, and
# 'interface' stays an ordinary name everywhere else: the field, the
# parameter, the local and the function below are all spelled with it.
# Interfaces may be namespace members, 'private' ones included, and a
# 'module private' file exports or keeps its own
# (tests/interface_module.w). The rejections are the
# interface_*_error_fixture.w files. Both front ends, both word sizes.
# wbuild: x64
# wbuild: step="bin/wv2 x86 --strict --streaming tests/interface_test.w -o bin/interface_streaming_test"
# wbuild: step="bin/interface_streaming_test"
# wbuild: step="bin/wv2 x64 --strict --streaming tests/interface_test.w -o bin/interface_streaming_64_test"
# wbuild: step="bin/interface_streaming_64_test"
# wbuild: step="bin/wv2 x86 --strict --ast-required tests/interface_test.w -o bin/interface_ast_required_test"
# wbuild: step="bin/interface_ast_required_test"
# wbuild: step="bin/wv2 symbols --json tests/interface_test.w" expect_stdout="\"name\": \"it_ordered\", \"kind\": \"interface\", \"type\": \"it_ordered[T]\"" expect_stdout="\"requirements\": [\"bool operator<(T a, T b)\"]" expect_stdout="\"requirements\": [\"int area(T* self)\", \"char* label(T* self)\", \"T* next(T* self, list[T*] others, int n)\"]" expect_stdout="\"name\": \"it_geo.sized\", \"kind\": \"interface\"" expect_stdout="\"name\": \"it_geo.hidden\", \"kind\": \"interface\", \"type\": \"it_geo.hidden[U]\"" expect_stdout="\"private_to\": \"it_geo\", \"requirements\": [\"bool operator==(U a, U b)\"]" expect_stdout="\"name\": \"it_marker\", \"kind\": \"interface\"" expect_stdout="\"requirements\": []" expect_stdout="\"name\": \"im_exported\", \"kind\": \"interface\"" expect_stdout="\"name\": \"tests.interface_module.im_kept\", \"kind\": \"interface\"" expect_stdout="\"private_to\": \"tests.interface_module\""
# wbuild: step="bin/wv2 symbols tests/interface_test.w" expect_stdout="interface it_ordered: it_ordered[T]" expect_stdout="requirement it_ordered.operator<: bool operator<(T a, T b)" expect_stdout="requirement it_shape.area: int area(T* self)" expect_stdout="interface it_geo.hidden: it_geo.hidden[U] (private to it_geo)"
# wbuild: step="bin/wv2 check --json tests/interface_test.w" reject_stdout="severity"
import lib.testing
import tests.interface_module


interface it_ordered[T]:
	bool operator<(T a, T b)


interface it_equatable[T]:
	bool operator==(T a, T b)


interface it_numeric[T]:
	T operator+(T a, T b)
	T operator-(T a, T b)
	T operator*(T a, T b)
	T operator/(T a, T b)
	T operator%(T a, T b)


# Method requirements: the receiver comes first, as a pointer; the other
# parameters and the result may mention the parameter too, or not at all.
interface it_shape[T]:
	int area(T* self)
	char* label(T* self)
	T* next(T* self, list[T*] others, int n)


# No requirement: satisfied by every type.
interface it_marker[T]:


# An explicit empty body, and prototypes that end in ';'.
interface it_empty[T]:
	pass


interface it_semicolons[T]:
	int size(T* self);
	bool operator==(T a, T b);


namespace it_geo:
	struct unit:
		int scale

	# Types of the namespace are named as its other members name them
	interface sized[T]:
		int size(T* self, unit* in)

	private interface hidden[U]:
		bool operator==(U a, U b)


# 'interface' is contextual: only 'interface NAME[' at the start of a
# declaration is the keyword.
struct it_message:
	char* interface
	int serial


int it_interface_length(char* interface):
	return strlen(interface)


int interface_of(it_message* m):
	return m.serial


void test_interface_is_an_ordinary_name():
	it_message m
	m.interface = c"org.w.Test"
	m.serial = 7
	assert_equal(10, it_interface_length(m.interface))
	assert_equal(7, interface_of(&m))
	int interface = m.serial + 1
	assert_equal(8, interface)


# A declaration emits nothing and leaves the names around it alone.
int it_ordered_count = 3


void test_declarations_emit_nothing():
	assert_equal(3, it_ordered_count)
	assert_equal(11, im_value())
