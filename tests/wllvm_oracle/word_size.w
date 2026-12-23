# tools/wllvm_oracle.w's own corpus: prints the word size, so a 32-bit
# build stands in for a backend that disagrees on standard output.
import lib.lib


int main():
	println(itoa(sizeof(int)))
	return 0
