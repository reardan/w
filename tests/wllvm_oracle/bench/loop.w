# tools/wllvm_oracle.w's own benchmark corpus: a short loop with a
# checksum both builds must print.
import lib.lib


int main():
	int sum = 0
	for i in range(200000): sum = (sum + i * 7) % 1000003
	println(f"checksum {sum}")
	return 0
