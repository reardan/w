/*
Host-capability test skips that CI can turn into failures (issue #531).

A test that cannot run on this host (no display, no /dev/kvm, no
python3/openssl peer for an interop check) reports it through
test_skip(message) instead of a bare println: the message is printed as
before and the call returns, so the test can carry on or exit 0. When
the environment sets W_CI_NO_SKIP (to any value), test_skip prints the
message, a note on stderr, and exits 1 instead, so a CI leg that is
meant to provide the capability fails loudly when it does not, rather
than passing on a SKIP line.

A runner that cannot provide /dev/kvm (GitHub's hosted runners expose it
on most machines, not all) sets W_CI_NO_KVM; test_skip_kvm then prints
its SKIP line and returns even under W_CI_NO_SKIP, so a KVM-less runner
skips the guest-execution tests instead of failing the whole leg.

Opt-in suites that need explicit configuration (WVM_TEST_KERNEL,
WVM_TEST_CGROUP, ...) keep plain SKIP lines: they are not missing host
capabilities, and CI only counts them.

Every skip that returns to its caller is counted in
capability_skip_count, and capability_skip_hook (when set) is called for
it. The lib/testing.w runner uses both to report the tests that skipped
by capability in its Summary line (docs/testing.md).
*/
import lib.lib
import lib.env


type capability_skip_callback = fn() -> void

int capability_skip_count              # skips that returned to their caller
capability_skip_callback* capability_skip_hook # called after each one (0 = none)


void capability_skip_note():
	capability_skip_count = capability_skip_count + 1
	if (capability_skip_hook != 0): capability_skip_hook()


# 1 when W_CI_NO_SKIP is set: skips are failures.
int capability_skip_strict():
	return env_get(c"W_CI_NO_SKIP") != 0


# Print message (one line, stdout). Under W_CI_NO_SKIP, exit 1.
void test_skip(char* message):
	println(message)
	if (capability_skip_strict()):
		print_error(c"W_CI_NO_SKIP is set: this skip is a failure\n")
		exit(1)
	capability_skip_note()


# test_skip for a missing /dev/kvm: a plain SKIP line when the runner
# declared it has none (W_CI_NO_KVM), otherwise test_skip.
void test_skip_kvm(char* message):
	if (env_get(c"W_CI_NO_KVM") != 0):
		println(message)
		capability_skip_note()
		return
	test_skip(message)
