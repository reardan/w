# tools/wllvm_oracle.w's own corpus: the exit status is the word size,
# so the two builds print the same lines and end differently.
import lib.lib


int main():
	println(c"same lines")
	return sizeof(int)
