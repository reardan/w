# Constructors fatally assert positive extents (docs/projects/ndarray.md
# "Construction and allocation": "a silent garbage descriptor is
# indistinguishable from a real one"). The precondition is one
# 'requires' clause per extent on ndarray_shape_init, so the report
# names the extent that is wrong.
# wbuild: expect_fail
# wbuild: expect_stderr="requires failed: n1 > 0"
# wbuild: expect_stderr="in ndarray_shape_init ("
# wbuild: expect_stderr="stack trace (most recent call first):"
# wbuild: expect_stderr="at main ("
import lib.lib
import lib.ndarray


void main():
	ndf a = ndf_new2(3, 0)
