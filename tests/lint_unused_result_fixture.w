# The always-on 'unused-result' warning (docs/projects/unused_result.md):
# every statement of reported() discards a result the rule reports. The
# expected messages, and the comparison of the two front ends, are in
# lint_unused_result_fixture.w.wbuild; the shapes that stay quiet are in
# lint_unused_result_clean_fixture.w.
import lib.lib
import lib.result


enum option[T]:
	none
	some(T value)


struct config:
	int port


struct parser:
	int position


namespace net:
	wresult[int]* resolve(int host):
		return result_new_ok[int](host)

	@must_use
	int reserve(int port):
		return port + 1


wresult[int]* parse_port(int x):
	if x < 0: return result_new_error[int](1)
	return result_new_ok[int](x)


wresult[config*]* parse_config(char* text):
	return result_new_error[config*](strlen(text))


option[int] find_port(int x):
	if x < 0: return option[int].none
	return option[int].some(x)


@must_use
int open_handle(char* path):
	return strlen(path)


@must_use("the lock is held on success")
int try_lock(int* lock):
	if *lock: return 0
	*lock = 1
	return 1


@must_use
int declared_first(int x);


int declared_first(int x):
	return x + 2


@must_use
T first_of[T](T a, T b):
	return a


wresult[int]* parser_next(parser* p):
	p.position = p.position + 1
	return result_new_ok[int](p.position)


@must_use
int parser_done(parser* p):
	return p.position > 3


type port_parser = fn(int) -> wresult[int]*


# A generic body is linted once, however many instances it has
T inside_generic[T](T x):
	parse_port(20)
	return x


int reported(int lock):
	parser p
	p.position = 0
	parser* pp = &p
	port_parser* through = parse_port
	parse_port(1)
	parse_config(c"x")
	find_port(2)
	open_handle(c"a")
	try_lock(&lock)
	declared_first(3)
	first_of[int](1, 2)
	first_of(3, 4)
	result_new_ok[int](5)
	p.parser_next()
	pp.parser_next()
	parser_next(&p)
	pp.parser_done()
	through(6)
	net.resolve(7)
	net.reserve(8)
	(parse_port(9))
	if lock: parse_port(10)
	while lock < 3:
		try_lock(&lock)
		lock = lock + 1
	for i in range(2): open_handle(c"b")
	return inside_generic[int](1) + inside_generic(2)


int main():
	return reported(0) == 3
