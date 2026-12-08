# A default after every variant is unreachable: a warning, not an error.
# wbuild: fixture_group=sum_type_error_test
# expect_stderr: 'default' is unreachable: every variant of 'shape' is matched
enum shape:
	circle(int r)
	rect(int w, int h)
	empty

int f(shape s):
	match s:
		case circle(r): return r
		case rect, empty: return 2
		default: return 0

int main():
	return f(shape.empty) - 2
