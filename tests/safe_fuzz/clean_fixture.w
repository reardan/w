# A checked program that returns 0 and releases everything it
# allocates: tools/wsafefuzz.w must accept it and report nothing.
import lib.safe
import lib.safe_buffer


own int* fx_box(int value):
	own int* p = new int
	*p = value
	return p


int main():
	own int* p = fx_box(41)
	ref int* view = p
	own WIntBuffer* b = int_buffer_new()
	int_buffer_push(b, *view)
	safe_println_int(int_buffer_get(b, 0))
	return 0
