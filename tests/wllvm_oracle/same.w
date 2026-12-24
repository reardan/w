# tools/wllvm_oracle.w's own corpus: a program that prints the same
# lines whichever way it is built.
import lib.lib


int main():
	println(c"same either way")
	return 0
