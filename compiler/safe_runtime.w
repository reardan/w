# Audited runtime implementation pins for the experimental safe subset.
# Only the call allowlist in safe.w exposes entry points. Any edit to this
# closure requires review of allocation, bounds and output contracts and
# an updated SHA-256 here; alternate import roots cannot inherit trust.
import lib.sha256

char* safe_runtime_digest(char* path):
	if (ends_with(path, c"/lib/memory_provenance.w")): return c"7058d2771dd74852ea8438f2e880372ef2860b09c50b2569dd5b999f491560fb"
	if (ends_with(path, c"/lib/safe_foreign_owner.w")): return c"0bddc7c2a00a2478f14e9aa0ab6b472e5f9c3ef20fcd5c5c56771f584b7d682e"
	if (ends_with(path, c"/lib/safe_typed_arena.w")): return c"a51e590b63b45371f40ef1b793a45415a15a472fa9156dbb7be85a41efb8567e"
	if (ends_with(path, c"/lib/safe_keyed_map.w")): return c"81d55248c6cc3e43a16ca73b9a701af63a7e20172767c94a8d598be5bf180dde"
	# map_find looks the key up with __w_hash_table_find (an entry index,
	# -1 when absent) now that the slot/state arrays are gone; same contract.
	if (ends_with(path, c"/lib/safe_hash.w")): return c"1978f02465ec171c12704a75fabc021f00fb5b9db2e5bbec81c5b2d2b36be89a"
	if (ends_with(path, c"/lib/safe_owned_vector.w")): return c"a2c00bac9caea4e5ad93e427ea794f80603fcd6ca610963c5ad210915e9a2630"
	if (ends_with(path, c"/lib/safe_vector.w")): return c"d430d21aaa3f39358a4ca381f6d519ae5f2ec90de9ed7aa3cfabba1db6c76757"
	if (ends_with(path, c"/lib/__arch__/arm64_darwin/android.w")): return c"c3dedd9815d6a3b7af6d035889328b6028af988db1caac5b10e6beba63413ee3"
	if (ends_with(path, c"/lib/__arch__/arm64_darwin/context.w")): return c"23abb972c712b19cdb7de44245451521ed6c6786039b51e5f4cb378f32e25547"
	if (ends_with(path, c"/lib/__arch__/arm64_darwin/syscalls.w")): return c"8b84efac43cc93406bd727f606b115f80b25b44ea5e90e962cba24958243c899"
	if (ends_with(path, c"/lib/darwin/context.w")): return c"64f2850916e604040424c9526d37dc186f5bd133570cad3877613ebe0b6fc511"
	# Metadata conversion uses fixed 144-byte input / 256-byte output bounds;
	# no allocation or ownership changes, and no new checked-call entry points.
	if (ends_with(path, c"/lib/darwin/syscalls.w")): return c"45c22f1278fe2e06a0548c78e3ebdcb0da7cb3b09b70f82b58f6e3315e582e61"
	if (ends_with(path, c"/lib/darwin/stat_layout.w")): return c"40e7339c326b459131b7a269db5a306d55f363e98f14750a96c78fb68a00a72c"
	if (ends_with(path, c"/lib/__arch__/arm64/android.w")): return c"c3dedd9815d6a3b7af6d035889328b6028af988db1caac5b10e6beba63413ee3"
	if (ends_with(path, c"/lib/__arch__/arm64/context.w")): return c"4a3249682fcff806dcc692c06388800598401f230dba49dc8deb231c28009438"
	if (ends_with(path, c"/lib/__arch__/arm64/syscalls.w")): return c"e4832ebe92ac88c25e42727364730a0b5fb1bde92409dad527047663ede683fa"
	if (ends_with(path, c"/lib/arm64/android_stat.w")): return c"01e04f94d5c3e5219a3e566c2acbd50146476f7d9ad4e009bdc642d437c1f483"
	if (ends_with(path, c"/lib/arm64/context.w")): return c"bdfaef1c545673869c21dea6e56c94fb161ffc2f00ea465e8149e472268f18f3"
	if (ends_with(path, c"/lib/arm64/syscalls.w")): return c"ed4eb5b28f5f92d6d8b9bbabd43002eada6f57f375295913c48a0d937c2c2514"
	if (ends_with(path, c"/lib/context_aarch64.w")): return c"fc896005c22d77c26b4e6f0a96aa744a6a8d854a69c2e6eebfb4542291a48fae"
	if (ends_with(path, c"/lib/fs_flags_arm64.w")): return c"fd653201b5973344f8bffe4dadf750c7f48d54c7b8e5c43e8a4ebc5a3b274fc6"
	if (ends_with(path, c"/lib/__arch__/wasm/android.w")): return c"c3dedd9815d6a3b7af6d035889328b6028af988db1caac5b10e6beba63413ee3"
	if (ends_with(path, c"/lib/__arch__/wasm/context.w")): return c"30ec7e03748df436e5789f2a421a8840c6e5fa92a658f5dbf83e1b85140449fa"
	if (ends_with(path, c"/lib/__arch__/wasm/syscalls.w")): return c"692d423a85153365205ff59d4e9fdaad144bbd42a3f1048b75d0b6e3bf671ebf"
	if (ends_with(path, c"/lib/__arch__/win64/android.w")): return c"c3dedd9815d6a3b7af6d035889328b6028af988db1caac5b10e6beba63413ee3"
	if (ends_with(path, c"/lib/__arch__/win64/context.w")): return c"f046288e32fb6135d7b485b97a13beae0b44e22cd8306f9b86957c1234326c81"
	# Wide (UTF-16) file, directory and startup calls: each conversion buffer
	# is a fresh VirtualAlloc released before the wrapper returns (getcwd
	# copies into the caller's buffer only after checking its size); the
	# startup argv/environment copies live for the process, as before. No
	# allocator or ownership changes, and no new checked-call entry points.
	# GENERIC_READ spelled cast(int, 2147483648) (same bit pattern) so the
	# decimal-literal wrap warning stays quiet; no contract change.
	# File calls report -errno instead of -1 (still negative) and read
	# returns 0 once a pipe's writers are gone; buffers keep their bounds.
	# argv parsing writes at most one byte per command-line byte. Statx,
	# poll, flock, process and console calls are not checked-call entry
	# points; the socket hooks stay 0 unless lib/net.w installs them.
	if (ends_with(path, c"/lib/__arch__/win64/syscalls.w")): return c"015b7da1e96ef2a34edc09dbb162bc7219d58ba8e5b9bd4899e8165627d7002f"
	if (ends_with(path, c"/code_generator/integer.w")): return c"27d1c7457ebb2680a7b2d01cb6724cc61fb7d679b2d6223a239a229f61889a2d"
	if (ends_with(path, c"/lib/__arch__/x64/android.w")): return c"c3dedd9815d6a3b7af6d035889328b6028af988db1caac5b10e6beba63413ee3"
	if (ends_with(path, c"/lib/__arch__/x64/context.w")): return c"ee3c5d5dc3c91bc1b7c13cf690bf1da4eda806216ee600b2981d5fe793fda032"
	if (ends_with(path, c"/lib/__arch__/x64/syscalls.w")): return c"acd91dabd567bd150ef64d210e56c81ed49a09bbbd115b9831784165912bcedc"
	if (ends_with(path, c"/lib/__arch__/x86/android.w")): return c"c3dedd9815d6a3b7af6d035889328b6028af988db1caac5b10e6beba63413ee3"
	if (ends_with(path, c"/lib/__arch__/x86/context.w")): return c"0260a9bcfb6bf0e19709785fe03b3eeb330976067253acbafd7917b5129211b8"
	if (ends_with(path, c"/lib/__arch__/x86/syscalls.w")): return c"2fd9083ac4915daaa40834a06d36e616e8dc9496ac4a7567b8951d5d73369ea8"
	if (ends_with(path, c"/lib/context_x86_64.w")): return c"b55b46dadbea0b84030851baff0547a270d22ec48223f758726e4ab9296f50f7"
	if (ends_with(path, c"/lib/hex.w")): return c"1139d5bf87e30a02ca930bb263328ae9a98de64ff4677f997beb933b091d4b8a"
	if (ends_with(path, c"/lib/lib.w")): return c"68aa1c28e9c165616b4d17be866eaff8f531fcb938f294f1dfc676b0ca58ac5d"
	if (ends_with(path, c"/lib/linux.w")): return c"e0ba57f22d74e271a6a6db7c55cef38a2943b7fe75a446ba152f766ef36b4cf6"
	# malloc_host_freelist_mode only fixes the backend choice before the
	# first allocation; memory_debug retries a failed free-time mprotect
	# after draining its quarantine. No allocation, bounds or output change.
	if (ends_with(path, c"/lib/memory.w")): return c"6e348bdae358178727d500ed29c42d8387b2aeae306f5262f940401017c16d9a"
	if (ends_with(path, c"/lib/memory_debug.w")): return c"27acfcc086e547b1d89ba4f54b006b45bc3e82c65685ee333b6e9186420d2e3a"
	if (ends_with(path, c"/lib/memory_freelist.w")): return c"3914deeecbd1076336d7d71c7ef948d437b5f2784de641b5e9b73134acdfd317"
	if (ends_with(path, c"/lib/not_android.w")): return c"0b7879e15efa239e400be597aea6bf591c1348a81c35c76b2fe598a194903032"
	if (ends_with(path, c"/lib/page_size.w")): return c"3bb1e2cc78bf4dea25ab2c2b59af56be951f5b8fbf8de281710c5ab866c7f572"
	if (ends_with(path, c"/lib/safe_foreign.w")): return c"bc265181309880ad5416d81d722a18b08cd0df30a4fb8ce3cf045aba52d5c18d"
	if (ends_with(path, c"/lib/safe_buffer.w")): return c"4b8efc51230de13849f81ec1dfbcf27cd995c1f2e0df9c09aa3a6caeea283b12"
	# Lock levels (docs/projects/threads.md "Lock levels"): safe_mutex_new_level
	# is safe_mutex_new with mutex_init_level, and safe_mutex_try_lock takes
	# the word through mutex_try_lock (the same single cmpxchg) so a leveled
	# mutex's guard is on record when its drop unlocks. Ownership unchanged.
	if (ends_with(path, c"/lib/safe_thread.w")): return c"a2bbb048d7a92824e774cf1791649cabd0a7229998ab67e4c660b1e8ccdee926"
	# The per-holder record of held levels: a thread's set is its own
	# anonymous mapping (no heap block), entries stay below count/capacity,
	# and the frame capture reads only frames whose return address lies in
	# this image. Reached only once a mutex has a nonzero level.
	if (ends_with(path, c"/lib/lock_level.w")): return c"53495dabb09bd4ccf7cb0c79ed1245b2d5c31f16b09668452d42d12937aee10b"
	# #699 review fixes: cond_wait reads seq atomically, the spawn ack reset
	# is an explicit relaxed store, and th_register clears a partial
	# registration; no allocation, ownership or entry-point changes.
	# wmutex gains a level word after the lock word (0 from mutex_init:
	# one compare per lock and unlock, nothing else); mutex_init_level and
	# mutex_try_lock are new, and a leveled mutex is checked through
	# lib/lock_level.w in lock, unlock, cond_wait and at thread exit.
	# Tracing (docs/projects/threads.md "Tracing"): each blocking primitive
	# tests thread_trace_off and, only while W_TRACE_THREADS is set, records
	# an event through lib/thread_trace.w; a spawned thread's ring pointer
	# is a thread_local. Locking, ownership and reclamation are unchanged.
	if (ends_with(path, c"/lib/thread.w")): return c"434dfe8ffb1a1ed15551cc6f43d1f2cadfbbd64e2742050a200c9bfb0fff8475"
	# The handler thunk also passes SysV registers (wllvm); its page and
	# allocation are unchanged. arm64 Darwin (signal_install_darwin) adds a
	# per-call sigaction freed before return and, once per thread without
	# one, a 128 KiB mmap'd alternate stack kept for the thread's lifetime;
	# x86/x64 paths are unchanged.
	if (ends_with(path, c"/lib/signal.w")): return c"81701510893299bb9143691e8104c5c9867807b815e4114526c5c0ad93b95748"
	if (ends_with(path, c"/lib/assert.w")): return c"56820763fe87be4f94c1212ac3d4badfc28baf6598137477e14ccdde0159c9d4"
	# The process-end hook: one function pointer, called by exit() and by
	# lib/crash.w's reporter. No allocation, no output.
	if (ends_with(path, c"/lib/exit_hook.w")): return c"0b8d494856079cc6cf6f8c0801a9ef3710a5ab08f3da116a62a94ffc65ebaa1a"
	# Thread and task event rings. Off unless W_TRACE_THREADS is set; then
	# each ring is its own anonymous mapping written only by its thread,
	# slot and table indexes stay below thread_trace_slots and
	# thread_trace_held_max, and the dump writes to the file the variable
	# names with plain system calls. No heap allocation on any path.
	if (ends_with(path, c"/lib/thread_trace.w")): return c"ebb49c6806c1292edc1c08e4b935074b98a2869ebac206d67a95d860f326228b"
	if (ends_with(path, c"/lib/thread_heap.w")): return c"d41ee413ab1b5f636599f62d7526c4d4b269010073e20d58810441fa3d68b01f"
	# st_call_site accepts LLVM's indirect call forms; reads stay bounded
	# by the same st_base check.
	if (ends_with(path, c"/lib/stack_trace.w")): return c"e1f39a5ba685aa6b34e32d7a352670585913791f2f3557dcefb1edf9ccf5e9ed"
	# exit() runs lib/exit_hook.w's hook (0 unless tracing is on) before
	# its exit_group; no other wrapper changes.
	if (ends_with(path, c"/lib/syscalls_linux_x86.w")): return c"76d40e312f4b51293539911a0537c80477df60411622cb3c68fc5ae6d535360c"
	if (ends_with(path, c"/lib/valgrind.w")): return c"793fe83498d76b5e8840c7ecdd807de90b935cd20a57eee6ec532105d93459dd"
	# Constant-returning stubs only: they allocate, read and write nothing.
	if (ends_with(path, c"/lib/win32_stubs.w")): return c"8457fee0b49ac5892f83cf2472c90115b048fdb0676df55d752ee9b730595ac7"
	# Compact-dict layout (docs/projects/scripting.md Phase R1): an
	# insertion-ordered entries array plus an (entry, hash) int32 index.
	# Every allocation is __w_alloc with __w_size_mul-checked sizes, entry
	# and index accesses stay below used / capacity, and the entry points
	# keep their signatures and contracts (value addresses stay valid until
	# the next insertion rebuilds the table, as before).
	if (ends_with(path, c"/structures/hash_table.w")): return c"244f7ebb2746dde273faf837e29966dcd0fba49fccec2a5b05558a39d77cfd6f"
	if (ends_with(path, c"/structures/prelude.w")): return c"f31e10b8d3101e7087b15f61307bfafd3a3ab8af534ccc91d1a1d73151786867"
	# K3 adds __w_div_trap beside __w_bounds_trap: it prints a fixed
	# message and the stack trace and exits, takes no arguments, and
	# allocates and stores nothing; every other entry point is unchanged.
	# K1 adds __w_contract_trap beside it: the same shape, with the
	# report passed in as a C string the compiler built.
	# K2 adds the seven __w_overflow_trap_* helpers, each a fixed message
	# in the shape of __w_div_trap, and rewrites three (1 << (bits-1)) - 1
	# bounds as ~(1 << (bits-1)) so they do not overflow.
	if (ends_with(path, c"/structures/w_list.w")): return c"380fcfaa3afaef21c5fb7a9b45a0aed267d6ca75a575d06b6b26f93199049f1f"
	return 0
