# A name is declared once within a namespace.
# expect_fail
# expect_stderr: symbol redefined: 'geo.f'
namespace geo:
	int f():
		return 1

	int f():
		return 2
# wbuild: fixture_group=namespace_error_test
