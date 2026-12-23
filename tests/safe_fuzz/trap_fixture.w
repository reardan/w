# A checked program whose second read is out of range: it must end in
# the checked trap, which tools/wsafefuzz.w does not count as a finding.
import lib.safe
import lib.safe_buffer


int main():
	own WIntBuffer* b = int_buffer_new()
	int_buffer_push(b, 3)
	safe_println_int(int_buffer_get(b, 0))
	safe_println_int(int_buffer_get(b, 5))
	return 0
