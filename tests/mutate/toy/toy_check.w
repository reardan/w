# The checks of bin/wmutate's own test: 'toy_check CASE' exits 0 when
# the case holds. With no argument it runs the cases the automatic
# mode measures (not "spin", which an edit can turn into a hang).
import lib.lib
import lib.args
import toy


int check_max():
	if (toy_max(3, 5) != 5): return 1
	if (toy_max(5, 3) != 5): return 1
	return toy_max(4, 4) != 4


int check_clamp_high():
	if (toy_clamp(9, 0, 5) != 5): return 1
	return toy_clamp(3, 0, 5) != 3


int check_spin():
	return toy_sum_below(4) != 6


int main(int argc, int argv):
	args_init(argc, argv)
	if (argc < 2): return check_max() + check_clamp_high()
	char* which = args_get(1)
	if (strcmp(which, c"max") == 0): return check_max()
	if (strcmp(which, c"clamp_high") == 0): return check_clamp_high()
	if (strcmp(which, c"spin") == 0): return check_spin()
	return 2
