# The interfaces everything shares (docs/projects/bounded_generics.md).
# An interface names the functions a type parameter must provide; a
# generic states it as a bound, 'T largest[T: ordered](T a, T b)', and a
# type satisfies it by having them, with nothing to declare:
#
#   - a struct, union or sum type by its operator definitions
#     ('bool operator<(money a, money b)') and its methods
#     ('int money_hash(money* self)');
#   - every other type by the built-in operator table: integers and
#     plain enums have all of these operators, floats and 'var' all but
#     '%', pointers '<' and '==' by address. 'char*' and 'string' are
#     equatable but not ordered: '<' on them compares addresses, so a
#     text key goes in a struct with its own operator<.
#
# The ordered comparisons '>' '<=' '>=' derive from operator<, and '!='
# from operator==, so a body bounded by 'ordered' may use all four and
# one bounded by 'equatable' both.
#
# Not imported automatically: 'import lib.interfaces'.
interface ordered[T]:
	bool operator<(T a, T b)


interface equatable[T]:
	bool operator==(T a, T b)


interface additive[T]:
	T operator+(T a, T b)
	T operator-(T a, T b)


interface numeric[T]:
	T operator+(T a, T b)
	T operator-(T a, T b)
	T operator*(T a, T b)
	T operator/(T a, T b)


# 'int hash(T* self)': for a struct 'money', the function
# 'int money_hash(money* self)'. A built-in type has no methods, so it
# cannot be hashable yet (bounded_generics.md, unit 4).
interface hashable[T]:
	int hash(T* self)
