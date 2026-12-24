# wbuild: x64
# lib/malloc_profile.w: what each site held when the heap was largest.
import lib.assert
import lib.malloc_profile


char* profile_keeper(int size):
	return cast(char*, malloc(size))


char* profile_churner(int size):
	return cast(char*, malloc(size))


char* profile_grower(char* old, int oldlen, int newlen):
	return realloc(old, oldlen, newlen)


# A pool: one block from malloc, handed out in pieces.
char* profile_pool
int profile_pool_used


char* profile_pool_alloc(int size):
	if (malloc_profile_on): malloc_profile_sub(size, 0)
	if (profile_pool == 0): profile_pool = cast(char*, malloc(65536))
	char* piece = profile_pool + profile_pool_used
	profile_pool_used = profile_pool_used + size
	return piece


char* profile_pool_user(int size):
	return profile_pool_alloc(size)


int main():
	int header = 2 * __word_size__
	char* before = cast(char*, malloc(100))
	malloc_profile_start(4)
	assert_equal(1, malloc_profile_on)
	# A second start changes nothing.
	malloc_profile_start(2)
	assert_equal(4, malloc_profile_depth)

	# Kept blocks: 1000 of 24 bytes (footprint 24 + header each).
	list[char*] kept = new list[char*]
	for i in range(1000): kept.push(profile_keeper(24))
	# Churn: 2 MB allocated and freed in pieces never shows at the peak
	# beyond the one piece live at a time.
	for i in range(2000):
		char* piece = profile_churner(1000)
		piece[0] = 1
		free(piece)
	# A block that grows is charged to the site that grew it.
	char* grown = profile_keeper(64)
	grown = profile_grower(grown, 64, 100000)
	# The peak: one large block on top.
	char* large = profile_churner(300000)
	large[0] = 1
	free(large)
	# Sub-allocations of a pool.
	for i in range(10): profile_pool_user(100)
	# A block from before the profile started is ignored.
	free(before)
	free(grown)
	malloc_profile_stop()
	assert_equal(0, malloc_profile_on)

	int keeper_bytes = 1000 * (24 + header)
	assert_equal(keeper_bytes, malloc_profile_bytes_in(c"profile_keeper", 0))
	assert_equal(keeper_bytes, malloc_profile_bytes_in(c"profile_keeper", 1))
	# At the peak the churner held only the large block.
	assert_equal(300000 + header, malloc_profile_bytes_in(c"profile_churner", 0))
	assert_equal(0, malloc_profile_bytes_in(c"profile_churner", 1))
	assert_equal(100000 + header, malloc_profile_bytes_in(c"profile_grower", 0))
	assert_equal(0, malloc_profile_bytes_in(c"profile_grower", 1))
	assert_equal(1000, malloc_profile_bytes_in(c"profile_pool_user", 2))
	asserts(c"the peak covers the kept, grown and large blocks", malloc_profile_peak() >= keeper_bytes + 400000 + 2 * header)
	asserts(c"the churned megabytes are not in the peak", malloc_profile_peak() < keeper_bytes + 400000 + 200000)

	malloc_profile_report(1, 8)
	for i in range(kept.length): free(kept[i])
	println(c"malloc_profile_test passed")
	return 0
