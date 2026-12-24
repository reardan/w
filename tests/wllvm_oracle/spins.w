# tools/wllvm_oracle.w's own corpus: never ends, like a server started
# with no arguments. The known list marks it 'skip'; without that entry
# the run is cut off at --timeout-ms.
int main():
	int n = 0
	while (1): n = n + 1
	return n
