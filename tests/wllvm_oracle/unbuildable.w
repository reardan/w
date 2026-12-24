# tools/wllvm_oracle.w's own corpus: unchecked W that a '--safe'
# compiler, standing in for the oracle, rejects alone.
import lib.lib


int main():
	int* cell = cast(int*, malloc(8))
	*cell = 3
	println(itoa(*cell))
	free(cell)
	return 0
