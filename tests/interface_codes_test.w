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
import lib.str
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


char* interface_codes_prelude = c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\ninterface shape[T]:\n\tint area(T* self)\n\n\ninterface modular[T]:\n\tT operator%(T a, T b)\n\n\nT largest[T: ordered](T a, T b):\n\tif (a < b): return b\n\treturn a\n\n\nint area_of[T: shape](T* value):\n\treturn value.area()\n\n\nT rest[T: modular](T a, T b):\n\treturn a % b\n\n\nstruct point:\n\tint x\n\n\nint point_area(point* self, int scale):\n\treturn self.x * scale\n\n\nnamespace geo:\n\tstruct circle:\n\t\tint r\n\n\tprivate int circle_area(circle* self):\n\t\treturn self.r\n\n\n"


# prelude + body reports message with code.
void interface_codes_expect_use(char* body, char* code, char* message):
	char* source = strjoin(interface_codes_prelude, body)
	interface_codes_expect(source, code, message)
	free(source)


void test_instantiation_codes():
	interface_codes_expect_use(c"int main():\n\tpoint p\n\tpoint q = largest[point](p, p)\n\treturn 0\n", c"W0542", c"type 'point' does not satisfy 'ordered': no 'bool operator<(point a, point b)'")
	interface_codes_expect_use(c"struct blob:\n\tint size\n\n\nint main():\n\tblob b\n\treturn area_of[blob](&b)\n", c"W0543", c"type 'blob' does not satisfy 'shape': no function 'blob_area' for 'int area(blob* self)'")
	interface_codes_expect_use(c"int main():\n\tint x = 1\n\treturn area_of[int](&x)\n", c"W0543", c"type 'int' does not satisfy 'shape': no method call on 'int' for 'int area(int* self)'")
	interface_codes_expect_use(c"int main():\n\tpoint p\n\treturn area_of[point](&p)\n", c"W0544", c"type 'point' does not satisfy 'shape': 'point_area' is 'int point_area(point*, int)', required 'int area(point* self)'")
	interface_codes_expect_use(c"int main():\n\tgeo.circle c\n\treturn area_of[geo.circle](&c)\n", c"W0545", c"type 'geo.circle' does not satisfy 'shape': 'circle_area' is private to namespace 'geo'")
	interface_codes_expect_use(c"int main():\n\tfloat f = rest[float](1.5, 2.5)\n\treturn 0\n", c"W0546", c"type 'float' does not satisfy 'modular': no built-in '%' on 'float'")
	interface_codes_expect_use(c"int main():\n\tchar* s = largest[char*](c\"b\", c\"a\")\n\treturn 0\n", c"W0547", c"type 'char*' does not satisfy 'ordered': '<' on 'char*' compares addresses, not text; wrap the text in a struct with operator<, or use a comparator")
	# the count of the other missing requirements keeps the first one's code
	interface_codes_expect(c"interface shape[T]:\n\tint area(T* self)\n\tint width(T* self)\n\tbool operator==(T a, T b)\n\n\nint area_of[T: shape](T* value):\n\treturn 1\n\n\nstruct blob:\n\tint size\n\n\nint main():\n\tblob b\n\treturn area_of[blob](&b)\n", c"W0543", c"type 'blob' does not satisfy 'shape': no function 'blob_area' for 'int area(blob* self)' (and 2 more requirements)")


# The record of a type that does not satisfy a bound: at the use, with
# the requirement, the bound, the function with the wrong signature and
# every other missing requirement as related locations, so a tool can
# generate each missing prototype from one record.
void test_instantiation_record():
	char* path = interface_codes_write(c"interface shape[T]:\n\tint area(T* self)\n\tchar* label(T* self)\n\tbool operator==(T a, T b)\n\n\nint area_of[T: shape](T* value):\n\treturn 1\n\n\nstruct blob:\n\tint size\n\n\nint blob_area(blob* self, int scale):\n\treturn 0\n\n\nint main():\n\tblob b\n\treturn area_of[blob](&b)\n")
	for m in range(2):
		char* flag = 0
		if (m == 0): flag = c"--streaming"
		char* out = interface_codes_check(path, flag)
		json_value* row = interface_codes_first(out)
		assert_strings_equal(c"type 'blob' does not satisfy 'shape': 'blob_area' is 'int blob_area(blob*, int)', required 'int area(blob* self)' (and 2 more requirements)", jfield_string(row, c"message"))
		assert_strings_equal(c"W0544", jfield_string(row, c"code"))
		assert_equal(21, jfield_int(row, c"line", -1))
		assert_equal(21, jfield_int(row, c"column", -1))
		assert_strings_equal(c"]", jfield_string(row, c"token"))
		json_value* related = jfield_array(row, c"related")
		assert1(related != 0)
		assert_equal(5, json_array_length(related))
		json_value* note = json_array_get(related, 0)
		assert_equal(2, jfield_int(note, c"line", -1))
		assert_equal(2, jfield_int(note, c"column", -1))
		assert_strings_equal(c"'shape' requires 'int area(T* self)'", jfield_string(note, c"message"))
		note = json_array_get(related, 1)
		assert_equal(7, jfield_int(note, c"line", -1))
		assert_equal(16, jfield_int(note, c"column", -1))
		assert_strings_equal(c"required by 'T: shape' of generic 'area_of'", jfield_string(note, c"message"))
		note = json_array_get(related, 2)
		assert_equal(15, jfield_int(note, c"line", -1))
		assert_strings_equal(c"'blob_area' is declared here", jfield_string(note, c"message"))
		note = json_array_get(related, 3)
		assert_equal(3, jfield_int(note, c"line", -1))
		assert_strings_equal(c"'shape' also requires 'char* label(T* self)': no function 'blob_label' for 'char* label(blob* self)'", jfield_string(note, c"message"))
		note = json_array_get(related, 4)
		assert_equal(4, jfield_int(note, c"line", -1))
		assert_strings_equal(c"'shape' also requires 'bool operator==(T a, T b)': no 'bool operator==(blob a, blob b)'", jfield_string(note, c"message"))
		json_free(row)
		free(out)
	unlink(path)
	free(path)


# Runs 'bin/wv2 check --json --quiet path' on a source expected to be
# clean, and checks that it is.
void interface_codes_expect_clean(char* source):
	char* path = interface_codes_write(source)
	char** args = strv_new(5)
	strv_set(args, 0, c"bin/wv2")
	strv_set(args, 1, c"check")
	strv_set(args, 2, c"--json")
	strv_set(args, 3, c"--quiet")
	strv_set(args, 4, path)
	process_result* result = process_run(args[0], args, 0, 0, 60000)
	free(cast(void*, args))
	assert1(result != 0)
	assert_strings_equal(c"", result.stdout_text)
	assert_equal(0, result.status)
	process_result_free(result)
	unlink(path)
	free(path)


# 'w check' probes a generic nothing instantiates with 'int'. For a
# bounded one that is only a fair question when 'int' satisfies the
# bounds: 'int' has no methods, so the shape-bounded generic is left
# alone, while the ordered one is still probed and its body's error
# found.
void test_check_probe_respects_bounds():
	interface_codes_expect_clean(c"interface shape[T]:\n\tint area(T* self)\n\n\nint area_of[T: shape](T* value):\n\treturn value.area()\n\n\nstruct holder[T: shape]:\n\tT* value\n")
	interface_codes_expect(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\nT largest[T: ordered](T a, T b):\n\tif (a < b): return missing\n\treturn a\n", c"W0001", c"Cannot find symbol: 'missing'")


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


char* interface_codes_definition_prelude = c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\ninterface shape[T]:\n\tint area(T* self)\n\n\nint area_of[S: shape](S* value):\n\treturn value.area()\n\n\nstruct framed[S: shape]:\n\tS inner\n\n\nint text_size(char* text):\n\treturn 0\n\n\n"


char* interface_codes_body(char* statement):
	char* source = strjoin(interface_codes_definition_prelude, c"T probe[T: ordered](T a, T b, T* p):\n\t")
	char* with_statement = strjoin(source, statement)
	free(source)
	source = strjoin(with_statement, c"\n\treturn a\n")
	free(with_statement)
	return source


# The statement, in the body of a generic nothing instantiates whose
# parameter is bounded by 'ordered', reports message with code.
void interface_codes_expect_body(char* statement, char* code, char* message):
	char* source = interface_codes_body(statement)
	interface_codes_expect(source, code, message)
	free(source)


# The definition check: what a bounded body may not do with a value of
# its parameter type. Each use is an error although no source
# instantiates the generic.
void test_definition_codes():
	char* missing = c"'T' is bounded by 'ordered', which does not provide "
	char* opaque = c"'T' is a bounded type parameter: "
	interface_codes_expect_body(c"T c = a + b", c"W0548", cstr(f"{missing}'+'"))
	interface_codes_expect_body(c"T c = a % b", c"W0548", cstr(f"{missing}'%'"))
	interface_codes_expect_body(c"int n = a & b", c"W0548", cstr(f"{missing}'&'"))
	interface_codes_expect_body(c"int n = a | b", c"W0548", cstr(f"{missing}'|'"))
	interface_codes_expect_body(c"int n = a ^ b", c"W0548", cstr(f"{missing}'^'"))
	interface_codes_expect_body(c"int n = a << 2", c"W0548", cstr(f"{missing}'<<' for 'T' and 'constant'"))
	interface_codes_expect_body(c"int n = 2 >> a", c"W0548", cstr(f"{missing}'>>' for 'constant' and 'T'"))
	interface_codes_expect_body(c"T c = -a", c"W0548", cstr(f"{missing}'-'"))
	interface_codes_expect_body(c"T c = ~a", c"W0548", cstr(f"{missing}'~'"))
	interface_codes_expect_body(c"bool n = !a", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"if (!a): return b", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"bool n = a || b", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"bool n = (b < a) || b", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"bool n = a && b", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"bool n = (b < a) && b", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"if (a == b): return b", c"W0548", cstr(f"{missing}'=='"))
	interface_codes_expect_body(c"if (a != b): return b", c"W0548", cstr(f"{missing}'!='"))
	interface_codes_expect_body(c"if (a < 1): return b", c"W0548", cstr(f"{missing}'<' for 'T' and 'constant'"))
	interface_codes_expect_body(c"int n = a.area()", c"W0548", cstr(f"{missing}a method 'area'"))
	interface_codes_expect_body(c"int n = p.area()", c"W0548", cstr(f"{missing}a method 'area'"))
	interface_codes_expect_body(c"int n = a.x", c"W0549", cstr(f"{opaque}it has no field 'x'"))
	interface_codes_expect_body(c"int n = p.x", c"W0549", cstr(f"{opaque}it has no field 'x'"))
	interface_codes_expect_body(c"int n = cast(int, a)", c"W0549", cstr(f"{opaque}'cast' needs a concrete type"))
	interface_codes_expect_body(c"T c = cast(T, 3)", c"W0549", cstr(f"{opaque}'cast' needs a concrete type"))
	interface_codes_expect_body(c"T c = 0", c"W0549", cstr(f"{opaque}a literal needs a concrete type"))
	interface_codes_expect_body(c"a = 1", c"W0549", cstr(f"{opaque}a literal needs a concrete type"))
	interface_codes_expect_body(c"int n = a", c"W0549", cstr(f"{opaque}it does not convert to 'int'"))
	interface_codes_expect_body(c"int n = text_size(a)", c"W0549", cstr(f"{opaque}it does not convert to 'char*'"))
	interface_codes_expect_body(c"char* s = c\"x\"\n\ta = s", c"W0549", cstr(f"{opaque}a value of type 'char*' does not convert to it"))
	interface_codes_expect_body(c"if (a): return b", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"while (a): return b", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"if ((b < a) && a): return b", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"int n = a ? 1 : 2", c"W0549", cstr(f"{opaque}a condition needs a concrete type"))
	interface_codes_expect_body(c"int n = a[0]", c"W0549", cstr(f"{opaque}indexing needs a concrete type"))
	interface_codes_expect_body(c"int n = a(1)", c"W0549", cstr(f"{opaque}a call needs a concrete type"))
	interface_codes_expect_body(c"int n = *a", c"W0549", cstr(f"{opaque}'*' needs a concrete type"))
	interface_codes_expect_body(c"int n = area_of[T](p)", c"W0457", c"'T' does not satisfy 'shape' required by 'S' of generic 'area_of'; add 'shape' to the bound of 'T'")
	interface_codes_expect_body(c"int n = area_of(p)", c"W0457", c"'T' does not satisfy 'shape' required by 'S' of generic 'area_of'; add 'shape' to the bound of 'T'")
	interface_codes_expect_body(c"framed[T] f", c"W0457", c"'T' does not satisfy 'shape' required by 'S' of generic struct 'framed'; add 'shape' to the bound of 'T'")


# The record of a definition check error: at the use (for an operator,
# the operand after it), with the bound as a related location.
void test_definition_record():
	char* source = interface_codes_body(c"T c = a +\n\t\tb")
	char* path = interface_codes_write(source)
	for m in range(2):
		char* flag = 0
		if (m == 0): flag = c"--streaming"
		char* out = interface_codes_check(path, flag)
		json_value* row = interface_codes_first(out)
		assert1(ends_with(jfield_string(row, c"file"), path))
		assert_equal(23, jfield_int(row, c"line", -1))
		assert_equal(3, jfield_int(row, c"column", -1))
		assert_strings_equal(c"b", jfield_string(row, c"token"))
		json_value* related = jfield_array(row, c"related")
		assert1(related != 0)
		assert_equal(1, json_array_length(related))
		json_value* note = json_array_get(related, 0)
		assert1(ends_with(jfield_string(note, c"file"), path))
		assert_equal(21, jfield_int(note, c"line", -1))
		assert_equal(12, jfield_int(note, c"column", -1))
		assert_strings_equal(c"'T: ordered' is declared here; add a requirement to 'ordered' or another bound to 'T'", jfield_string(note, c"message"))
		json_free(row)
		free(out)
	unlink(path)
	free(path)
	free(source)


# 'w check' with arguments: its exit status, and its stdout into *out
# (the caller frees it).
int interface_codes_run(char* path, char* flag, char** out):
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
	int status = result.status
	*out = strclone(result.stdout_text)
	process_result_free(result)
	return status


# What the check covers and what turns it off: a generic with an
# unbounded parameter keeps the [int] probe, under which '+' on two
# values of the bounded parameter is fine; '--no-definition-check' gives
# a fully bounded one the same probe back; and a body whose every use is
# provided is clean.
void test_definition_check_scope():
	char* out = 0
	char* mixed = interface_codes_write(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\nT total[T: ordered, U](T a, T b, U other):\n\treturn a + b\n")
	assert_equal(0, interface_codes_run(mixed, 0, &out))
	assert_strings_equal(c"", out)
	free(out)
	unlink(mixed)
	free(mixed)
	char* bounded = interface_codes_write(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\nT total[T: ordered](T a, T b):\n\treturn a + b\n")
	assert_equal(1, interface_codes_run(bounded, 0, &out))
	assert1(contains(out, c"W0548"))
	free(out)
	assert_equal(0, interface_codes_run(bounded, c"--no-definition-check", &out))
	assert_strings_equal(c"", out)
	free(out)
	unlink(bounded)
	free(bounded)
	interface_codes_expect_clean(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\nT largest[T: ordered](T* values, int count):\n\tT best = values[0]\n\tfor i in range(count):\n\t\tif (best < values[i]): best = values[i]\n\treturn best\n")


# With no instantiation to report them, 'w check' reads a bounded body's
# warnings from the definition check, as its [int] probe did.
void test_definition_check_warnings():
	char* out = 0
	char* path = interface_codes_write(c"interface ordered[T]:\n\tbool operator<(T a, T b)\n\n\nT largest[T: ordered](T a, T b):\n\tif (a < b): return b\n    return a\n")
	interface_codes_run(path, 0, &out)
	assert1(contains(out, c"\"severity\": \"warning\""))
	assert1(contains(out, c"\"line\": 7"))
	free(out)
	unlink(path)
	free(path)
