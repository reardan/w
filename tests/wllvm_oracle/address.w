# tools/wllvm_oracle.w's own corpus: prints an address, which no two
# builds share; the comparison masks it.
import lib.lib


int wo_fixture_cell


int main():
	println(f"cell at {hex_word(cast(int, &wo_fixture_cell))}")
	return 0
