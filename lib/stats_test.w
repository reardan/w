# wbuild: x64
import lib.testing
import lib.format
import lib.container
import lib.stats


void assert_float_bits(int want, float got):
	assert_equal_hex(want, float_bits(got))


void test_sum():
	list[float] xs = list[float]{1.5, 2.25, 3.25}
	assert_float_bits(0x40e00000, stats_sum(xs))    # exactly 7.0

	list[float] empty = list[float]{}
	assert_float_bits(0x00000000, stats_sum(empty))

	# Neumaier compensation: the naive running total collapses to 0.0
	# because 1e8 + 1.0 rounds to 1e8 in float32.
	list[float] cancel = list[float]{100000000.0, 1.0, -100000000.0}
	assert_near(1.0, stats_sum(cancel))


void test_mean():
	list[float] xs = list[float]{1.0, 2.0, 3.0, 4.0}
	assert_near(2.5, stats_mean(xs))

	list[float] one = list[float]{7.5}
	assert_near(7.5, stats_mean(one))

	list[float] negative = list[float]{-3.0, 3.0}
	assert_near(0.0, stats_mean(negative))


void test_min_max():
	list[float] xs = list[float]{2.5, -1.5, 4.0, 0.5}
	assert_near(-1.5, stats_min(xs))
	assert_near(4.0, stats_max(xs))

	list[float] one = list[float]{3.25}
	assert_near(3.25, stats_min(one))
	assert_near(3.25, stats_max(one))


void test_variance():
	# population variance of {1, 2, 3, 4} is 1.25; sample is 5/3
	list[float] xs = list[float]{1.0, 2.0, 3.0, 4.0}
	assert_near(1.25, stats_variance(xs))
	assert_near(1.6666667, stats_variance(xs, 1))
	assert_near(1.1180339, stats_stddev(xs))
	assert_near(1.2909944, stats_stddev(xs, 1))

	# single element: population variance is 0
	list[float] one = list[float]{42.0}
	assert_near(0.0, stats_variance(one))

	# constant data: exactly zero, the clamp guards roundoff
	list[float] flat = list[float]{5.0, 5.0, 5.0}
	assert_near(0.0, stats_variance(flat))


# The 1e6-offset set: deviations are {-1, 0, +1}, so the population
# variance is 2/3. The naive E[x^2] - mean^2 formula loses all
# significance at this offset in float32; the corrected two-pass keeps
# full precision because 1e6 + 3 is still exact in a 24-bit mantissa.
void test_variance_offset():
	list[float] xs = list[float]{1000001.0, 1000002.0, 1000003.0}
	assert_near(0.6666667, stats_variance(xs))
	assert_near(1000002.0, stats_mean(xs))


void test_acc():
	stats_acc a
	a.init()
	assert_equal(0, a.count)
	a.add(1.0)
	a.add(2.0)
	a.add(3.0)
	a.add(4.0)
	assert_equal(4, a.count)
	assert_near(2.5, a.mean)
	assert_near(1.0, a.min)
	assert_near(4.0, a.max)
	# default ddof through method sugar and explicit ddof agree with the
	# batch functions
	assert_near(1.25, a.variance())
	assert_near(1.6666667, a.variance(1))
	assert_near(1.1180339, a.stddev())

	# reset via init
	a.init()
	a.add(-2.5)
	assert_equal(1, a.count)
	assert_near(-2.5, a.mean)
	assert_near(-2.5, a.min)
	assert_near(-2.5, a.max)
	assert_near(0.0, a.variance())


void test_acc_matches_batch():
	list[float] xs = list[float]{0.5, -1.25, 3.75, 2.0, -0.5, 1.25}
	stats_acc a
	a.init()
	int i = 0
	while (i < xs.length):
		a.add(xs[i])
		i = i + 1
	assert_near(stats_mean(xs), a.mean)
	assert_near(stats_min(xs), a.min)
	assert_near(stats_max(xs), a.max)
	assert_near(stats_variance(xs), a.variance())
	assert_near(stats_variance(xs, 1), a.variance(1))


void test_acc_merge():
	# merge of two halves equals one pass over the whole
	stats_acc whole
	whole.init()
	stats_acc left
	left.init()
	stats_acc right
	right.init()
	list[float] xs = list[float]{1.5, -2.0, 3.25, 0.75, 4.5, -1.25}
	int i = 0
	while (i < xs.length):
		whole.add(xs[i])
		if (i < 3): left.add(xs[i])
		else: right.add(xs[i])
		i = i + 1
	left.merge(&right)
	assert_equal(whole.count, left.count)
	assert_near(whole.mean, left.mean)
	assert_near(whole.min, left.min)
	assert_near(whole.max, left.max)
	assert_near(whole.variance(1), left.variance(1))

	# merging an empty accumulator changes nothing
	stats_acc empty
	empty.init()
	left.merge(&empty)
	assert_equal(whole.count, left.count)
	assert_near(whole.mean, left.mean)

	# merging into an empty accumulator copies
	empty.merge(&whole)
	assert_equal(whole.count, empty.count)
	assert_near(whole.mean, empty.mean)
	assert_near(whole.variance(), empty.variance())


void assert_ascending(list[float] xs):
	int i = 1
	while (i < xs.length):
		assert1(xs[i - 1] <= xs[i])
		i = i + 1


void test_sort():
	list[float] reversed = list[float]{5.0, 4.0, 3.0, 2.0, 1.0}
	stats_sort(reversed)
	assert_ascending(reversed)
	assert_near(1.0, reversed[0])
	assert_near(5.0, reversed[4])

	list[float] dupes = list[float]{2.5, -1.0, 2.5, 0.0, -1.0, 7.5}
	stats_sort(dupes)
	assert_ascending(dupes)
	assert_near(-1.0, dupes[0])
	assert_near(-1.0, dupes[1])
	assert_near(7.5, dupes[5])

	list[float] one = list[float]{3.0}
	stats_sort(one)
	assert_near(3.0, one[0])

	list[float] empty = list[float]{}
	stats_sort(empty)
	assert_equal(0, empty.length)

	list[float] sorted = list[float]{1.0, 2.0, 3.0}
	stats_sort(sorted)
	assert_ascending(sorted)


void test_sorted_copy():
	list[float] xs = list[float]{3.0, 1.0, 2.0}
	list[float] out = stats_sorted(xs)
	assert_ascending(out)
	# the input is untouched
	assert_near(3.0, xs[0])
	assert_near(1.0, xs[1])
	assert_near(2.0, xs[2])
	list_free[float](out)


void test_quantile():
	list[float] xs = list[float]{4.0, 1.0, 3.0, 2.0}
	# endpoints are min and max
	assert_near(1.0, stats_quantile(xs, 0.0))
	assert_near(4.0, stats_quantile(xs, 1.0))
	# type 7: h = 0.25 * 3 = 0.75 interpolates 1 and 2
	assert_near(1.75, stats_quantile(xs, 0.25))
	assert_near(2.5, stats_quantile(xs, 0.5))

	list[float] one = list[float]{9.0}
	assert_near(9.0, stats_quantile(one, 0.0))
	assert_near(9.0, stats_quantile(one, 0.5))
	assert_near(9.0, stats_quantile(one, 1.0))


void test_median():
	list[float] odd = list[float]{7.0, 1.0, 3.0}
	assert_near(3.0, stats_median(odd))

	list[float] even = list[float]{1.0, 2.0, 3.0, 4.0}
	assert_near(2.5, stats_median(even))


void test_mode_int():
	list[int] xs = list[int]{1, 2, 2, 3}
	assert_equal(2, stats_mode_int(xs))

	# tie between 3 and 2 (two occurrences each): 3 was seen first
	list[int] tie = list[int]{3, 2, 2, 3, 1}
	assert_equal(3, stats_mode_int(tie))

	# all distinct: every count is 1, the first element wins
	list[int] distinct = list[int]{5, 1, 3}
	assert_equal(5, stats_mode_int(distinct))

	list[int] one = list[int]{4}
	assert_equal(4, stats_mode_int(one))

	# negative values count like any other key
	list[int] negatives = list[int]{-7, 2, -7, 2, -7}
	assert_equal(-7, stats_mode_int(negatives))

	# a late surge beats an early tie: 9 only pulls ahead at the end
	list[int] surge = list[int]{4, 9, 4, 9, 9}
	assert_equal(9, stats_mode_int(surge))

	# enough distinct keys to force map growth past the initial capacity
	list[int] wide = new list[int]
	for i in range(100): wide.push(i % 37)
	# 0 through 25 appear three times, 26 through 36 twice: 0 is first
	assert_equal(0, stats_mode_int(wide))
	wide.push(17)
	# 17 now appears four times, strictly the most frequent
	assert_equal(17, stats_mode_int(wide))
	list_free[int](wide)


# stats_mode_int ties first-seen (map insertion order); stats_mode ties
# to the smallest (sorted-run scan). The same data shows the contrast.
void test_mode_tiebreak_contrast():
	list[int] first_seen = list[int]{3, 2, 2, 3, 1}
	assert_equal(3, stats_mode_int(first_seen))
	list[float] smallest = list[float]{3.0, 2.0, 2.0, 3.0, 1.0}
	assert_near(2.0, stats_mode(smallest))


void test_mode():
	list[float] xs = list[float]{1.0, 2.0, 2.0, 3.0}
	assert_near(2.0, stats_mode(xs))

	# tie between 2.0 and 3.0: the smallest wins
	list[float] tie = list[float]{3.0, 2.0, 2.0, 3.0, 1.0}
	assert_near(2.0, stats_mode(tie))

	# all distinct: every run has length 1, the smallest wins
	list[float] distinct = list[float]{5.0, 1.0, 3.0}
	assert_near(1.0, stats_mode(distinct))

	list[float] one = list[float]{4.5}
	assert_near(4.5, stats_mode(one))


# Domain errors are 'requires' clauses (lib/stats.w).
float stats_bad_q


void stats_mean_of_nothing():
	list[float] xs = new list[float]
	stats_mean(xs)


void stats_variance_of_one_sample():
	list[float] xs = list[float]{1.0}
	stats_variance(xs, 1)


void stats_quantile_out_of_range():
	list[float] xs = list[float]{1.0, 2.0}
	stats_quantile_sorted(xs, stats_bad_q)


void stats_acc_variance_of_nothing():
	stats_acc a
	a.init()
	stats_acc_variance(&a)


void test_domain_errors_are_contracts():
	expect_trap(stats_mean_of_nothing, c"requires failed: xs.length > 0\n  in stats_mean (")
	expect_trap(stats_variance_of_one_sample, c"requires failed: xs.length > ddof\n  in stats_variance (")
	stats_bad_q = 1.5
	expect_trap(stats_quantile_out_of_range, c"requires failed: q <= 1.0\n  in stats_quantile_sorted (")
	stats_bad_q = 0.0 - 0.5
	expect_trap(stats_quantile_out_of_range, c"requires failed: q >= 0.0\n  in stats_quantile_sorted (")
	expect_trap(stats_acc_variance_of_nothing, c"requires failed: a.count > ddof\n  in stats_acc_variance (")
