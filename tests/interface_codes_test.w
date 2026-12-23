# wbuild: target=interface_codes_test tag=tests dep=wv2
# wbuild: step="bin/wv2 tests/interface_codes_test.w -o bin/interface_codes_test"
# wbuild: step="bin/interface_codes_test"
/*
The stable codes of the interface and bounded-generic diagnostics
(docs/projects/bounded_generics.md; the table in compiler/diagnostics.w):
each row's message, as 'w check --json' reports it, carries the code the
design doc lists for it, under both front ends. The message texts
themselves are pinned by the interface_*_error_fixture.w and
bounded_generic_*_error_fixture.w files.
*/
import lib.testing
import lib.process
import lib.file
import lib.utf8
import tools.manifest_json


int interface_codes_serial


char* interface_codes_write(char* text):
	interface_codes_serial = interface_codes_serial + 1
	char* path = cstr(f"bin/interface_codes_{getpid()}_{interface_codes_serial}.w")
	assert1(file_write_text(path, text))
	return path


# Runs 'bin/wv2 check --json --quiet [flag] path' and returns its stdout.
char* interface_codes_check(char* path, char* flag):
	char** args = strv_new(6)
	strv_set(args, 0, c"bin/wv2")
	strv_set(args, 1, c"check")
	strv_set(args, 2, c"--json")
	strv_set(args, 3, c"--quiet")
	int at = 4
	if (flag != 0):
		strv_set(args, at, flag)
		at = at + 1
	strv_set(args, at, path)
	process_result* result = process_run(args[0], args, 0, 0, 60000)
	free(cast(void*, args))
	assert1(result != 0)
	assert_equal(1, result.status)
	assert_strings_equal(c"", result.stderr_text)
	char* out = strclone(result.stdout_text)
	process_result_free(result)
	return out


# The first NDJSON record of text, parsed.
json_value* interface_codes_first(char* text):
	int length = 0
	while ((text[length] != 0) && (text[length] != 10)): length = length + 1
	char* one = cast(char*, malloc(length + 1))
	for i in range(length): one[i] = text[i]
	one[length] = 0
	json_value* row = json_parse(one)
	free(one)
	assert1(row != 0)
	return row


# source reports message with code as its first diagnostic, under the
# streaming and the AST front end alike.
void interface_codes_expect(char* source, char* code, char* message):
	char* path = interface_codes_write(source)
	for m in range(2):
		char* flag = 0
		if (m == 0): flag = c"--streaming"
		char* out = interface_codes_check(path, flag)
		json_value* row = interface_codes_first(out)
		assert_strings_equal(message, jfield_string(row, c"message"))
		assert_strings_equal(code, jfield_string(row, c"code"))
		assert_strings_equal(c"error", jfield_string(row, c"severity"))
		json_free(row)
		free(out)
	unlink(path)
	free(path)


void test_interface_body_codes():
	interface_codes_expect(c"interface shape[T]:\n\tint x\n", c"W0450", c"an interface body holds function prototypes (found 'int x')")
	interface_codes_expect(c"interface shape[T]: int area(T* self)\n", c"W0450", c"an interface body starts on a new, indented line")
	interface_codes_expect(c"interface counted[T]:\n\tint count()\n", c"W0451", c"requirement 'int count()' does not mention 'T'")
	interface_codes_expect(c"interface shape[T]:\n\tint area(T self)\n", c"W0452", c"a method requirement takes 'T*' first: 'int area(T self)' (method calls pass the receiver's address)")
	interface_codes_expect(c"interface ordered[T]:\n\tbool operator>=(T a, T b)\n", c"W0453", c"operator '>=' is derived from operator '<'; require 'bool operator<' instead")
	interface_codes_expect(c"interface equatable[T]:\n\tbool operator!=(T a, T b)\n", c"W0453", c"operator '!=' is derived from operator '=='; require 'bool operator==' instead")
	interface_codes_expect(c"interface shape[T]:\n\tint area(T* self)\n\tint area(T* self)\n", c"W0454", c"interface 'shape' already requires 'area'")
	interface_codes_expect(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\tbool operator<(T a, T b)\n", c"W0454", c"interface 'ordered' already requires 'operator<'")
	interface_codes_expect(c"interface scalable[T]:\n\tT operator*(T a, int k)\n", c"W0456", c"an operator requirement takes two parameters of type 'T': 'T operator*(T a, int k)'")


void test_interface_header_codes():
	interface_codes_expect(c"interface 3[T]:\n\tint area(T* self)\n", c"W0455", c"interface name expected after 'interface'")
	interface_codes_expect(c"interface converts[A, B]:\n\tB convert(A* self)\n", c"W0455", c"interface 'converts' takes exactly one type parameter: 'interface NAME[T]:'")
	interface_codes_expect(c"interface shape[T]:\n\tint area(T* self)\ninterface shape[T]:\n\tint area(T* self)\n", c"W0455", c"interface 'shape' redefined")


void test_bound_header_codes():
	interface_codes_expect(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\nT largest[T: orderd](T a, T b):\n\treturn a\n", c"W0458", c"unknown interface 'orderd'")
	interface_codes_expect(c"struct point:\n\tint x\n\n\nstruct holder[T: point]:\n\tT value\n", c"W0459", c"'point' is not an interface")
	interface_codes_expect(c"T largest[T: ](T a, T b):\n\treturn a\n", c"W0541", c"the bound of 'T' needs an interface name, found ']'")
	interface_codes_expect(c"T largest[U, T: 3](T a, U b):\n\treturn a\n", c"W0541", c"the bound of 'T' needs an interface name, found '3'")
	interface_codes_expect(c"T largest[T: geo.](T a, T b):\n\treturn a\n", c"W0541", c"the bound of 'T' needs a name after 'geo.'")
	interface_codes_expect(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\nenum option[T: ordered + ordered]:\n\tnone\n\tsome(T value)\n", c"W0541", c"the bound of 'T' repeats 'ordered'")
	interface_codes_expect(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\ninterface sortable[T: ordered]:\n\tbool operator==(T a, T b)\n", c"W0455", c"interface 'sortable' takes an unbounded type parameter: 'interface NAME[T]:'")
	interface_codes_expect(c"import tests.bounded_generic_module\n", c"W0540", c"exported generic 'bm_once' is bounded by 'bm_detail', which is private to module 'tests.bounded_generic_module'")


# A bound's error is reported where the bound is written: the header of
# the generic, in the file that defines it, with the did-you-mean help.
void test_bound_error_location():
	char* path = interface_codes_write(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\nT largest[T: ordered, U: orderd](T a, U b):\n\treturn a\n")
	for m in range(2):
		char* flag = 0
		if (m == 0): flag = c"--streaming"
		char* out = interface_codes_check(path, flag)
		json_value* row = interface_codes_first(out)
		assert1(ends_with(jfield_string(row, c"file"), path))
		assert_equal(5, jfield_int(row, c"line", -1))
		assert_equal(26, jfield_int(row, c"column", -1))
		assert_equal(32, jfield_int(row, c"end_column", -1))
		assert_strings_equal(c"orderd", jfield_string(row, c"token"))
		assert_strings_equal(c"did you mean 'ordered'?", jfield_string(row, c"help"))
		json_free(row)
		free(out)
	unlink(path)
	free(path)
	char* importer = interface_codes_write(c"import tests.bounded_generic_module\n")
	char* out = interface_codes_check(importer, 0)
	json_value* row = interface_codes_first(out)
	assert1(ends_with(jfield_string(row, c"file"), c"tests/bounded_generic_module.w"))
	assert_equal(16, jfield_int(row, c"line", -1))
	assert_strings_equal(c"bm_detail", jfield_string(row, c"token"))
	json_free(row)
	free(out)
	unlink(importer)
	free(importer)


# A redefinition's record names the first declaration.
void test_interface_redefined_note():
	char* path = interface_codes_write(c"interface shape[T]:\n\tint area(T* self)\n\n\ninterface shape[U]:\n\tint area(U* self)\n")
	char* out = interface_codes_check(path, 0)
	json_value* row = interface_codes_first(out)
	assert_equal(5, jfield_int(row, c"line", -1))
	assert_equal(11, jfield_int(row, c"column", -1))
	json_value* related = jfield_array(row, c"related")
	assert1(related != 0)
	assert_equal(1, json_array_length(related))
	json_value* note = json_array_get(related, 0)
	assert_equal(1, jfield_int(note, c"line", -1))
	assert_equal(11, jfield_int(note, c"column", -1))
	assert_strings_equal(c"previous declaration of interface 'shape' is here", jfield_string(note, c"message"))
	json_free(row)
	free(out)
	unlink(path)
	free(path)
