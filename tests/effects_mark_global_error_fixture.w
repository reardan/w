# An effect mark states something about a function body; a global has
# none (grammar/object_attributes.w).
# expect_fail
# expect_stderr: effect marks ('@no_io', '@no_alloc', '@pure', '@assume_pure') apply to a function, not to a global
@pure
int effects_marked_global


int main():
	return effects_marked_global
# wbuild: fixture_group=effects_error_test
