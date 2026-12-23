# Private namespace members (docs/projects/namespaces.md, "Privacy";
# compiler/namespace.w): 'private' on a function, global, constant,
# struct, enum, type alias, method and nested namespace, used from the
# declaring namespace, from nested namespaces and from a reopened block
# in another file, on both front ends. The rejections are the
# namespace_private_*_error_fixture.w files.
# wbuild: x64
# wbuild: step="bin/wv2 x86 --strict --streaming tests/namespace_private_test.w -o bin/namespace_private_streaming_test"
# wbuild: step="bin/namespace_private_streaming_test"
# wbuild: step="bin/wv2 x86 --strict --ast-required tests/namespace_private_test.w -o bin/namespace_private_ast_required_test"
# wbuild: step="bin/namespace_private_ast_required_test"
# wbuild: step="bin/wv2 x64 --strict --streaming tests/namespace_private_test.w -o bin/namespace_private_streaming_64_test"
# wbuild: step="bin/namespace_private_streaming_64_test"
# wbuild: step="bin/wv2 symbols --json tests/namespace_private_test.w" expect_stdout="\"name\": \"geo.helper\", \"kind\": \"function\"" expect_stdout="\"private_to\": \"geo\"" expect_stdout="\"private_to\": \"geo.inner\"" expect_stdout="\"private_to\": \"vault\""
# wbuild: step="bin/wv2 check --json tests/namespace_private_test.w" reject_stdout="severity"
import lib.testing
import tests.namespace_private_module


# A global with a private member's name is a different symbol
int helper(int x):
	return 0 - x


namespace geo:
	private int scale = 3

	private const int LIMIT = 10

	private type meters = int

	private int helper(int x):
		return x * scale

	private struct node:
		int v

	private union cell:
		int i
		char c

	private enum mode:
		fast
		slow

	struct rect:
		int w
		int h

	# A private method: only code inside geo can call r.secret()
	private int rect_secret(rect* r):
		return r.w

	int rect_area(rect* r):
		return r.w * r.h + r.secret()

	int api(int x):
		node n
		n.v = helper(x)
		mode m = slow
		meters length = LIMIT
		cell c
		c.i = 0
		return n.v + m + length + c.i

	# A private namespace: its members are reached only from inside geo
	private namespace hidden:
		int depth():
			return 7

		struct probe:
			int at

	namespace inner:
		private int deep():
			return 1

		# A nested namespace sees the enclosing namespace's private
		# members, qualified or not
		int twice():
			return helper(2) + geo.helper(2) + deep() + hidden.depth()

	int reach():
		hidden.probe p
		p.at = 5
		return inner.twice() + hidden.depth() + geo.hidden.depth() + p.at


# Reopening a namespace gives the new block the same view
namespace geo:
	int again():
		return helper(1) + scale + hidden.depth()

	namespace inner:
		int thrice():
			return deep() + inner.deep() + geo.inner.deep()


# Reopening a namespace another file declared: its private members too
namespace vault:
	int peek():
		return stored + unlock(1)


void test_private_members_inside():
	assert_equal(12 + 1 + 10, geo.api(4))
	assert_equal(3 + 3 + 7, geo.again())


void test_private_method():
	geo.rect r
	r.w = 2
	r.h = 5
	assert_equal(12, geo.rect_area(&r))
	assert_equal(12, r.area())


void test_nested_namespaces():
	assert_equal(6 + 6 + 1 + 7, geo.inner.twice())
	assert_equal(20 + 7 + 7 + 5, geo.reach())
	assert_equal(3, geo.inner.thrice())


void test_global_with_a_private_name():
	# The unqualified name outside geo is the global, never geo.helper
	assert_equal(-5, helper(5))


void test_other_module():
	assert_equal(42, vault.open(2))
	assert_equal(40 + 41, vault.peek())


using geo


void test_using_skips_nothing_public():
	# 'using geo' brings the public members in; the private ones are an
	# error to name (namespace_private_using_error_fixture.w)
	rect r
	r.w = 1
	r.h = 4
	assert_equal(5, rect_area(&r))
	assert_equal(23, api(4))
