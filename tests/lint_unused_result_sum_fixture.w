# 'unused-result' on sum types named 'result' and 'option'
# (docs/projects/unused_result.md). The file imports nothing: a type
# named 'result' cannot be declared in a program that pulls in the
# print runtime, whose 'result[out + j] = ...' statements then read as
# declarations (structures/prelude.w).
enum result[T, E]:
	ok(T value)
	err(E error)


enum option:
	none
	some(int value)


# Not a result or an option, whatever its variants are called
enum outcome:
	ok(int value)
	err(int code)


result[int, int] check_port(int x):
	if x < 0: return result[int, int].err(x)
	return result[int, int].ok(x)


option find_port(int x):
	if x < 0: return option.none
	return option.some(x)


outcome try_port(int x):
	if x < 0: return outcome.err(x)
	return outcome.ok(x)


int main():
	check_port(1)
	find_port(2)
	try_port(3)
	_ := check_port(4)
	_ := find_port(5)
	return 0
