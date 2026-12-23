# Stands in for the compiler in bin/wmutate's own test: a variant with
# 'build: compiler' compiles this file into the scratch tree's bin/wv2,
# and an edit to toy.w that no longer compiles is a build failure.
import toy


int main():
	return toy_max(0, 0)
