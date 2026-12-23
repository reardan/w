# Releases

W ships as GitHub releases: SemVer tags (`vX.Y.Z`) built and published by
`.github/workflows/release.yml`. Every binary in a release comes from a
verified self-host fixpoint — the workflow runs the full test suite plus
`verify`, `verify_x64`, `verify_win`, `verify_wasm` in a matrix of Linux
runners (one leg per target, so wall time is the slowest verify, not the
sum) and `verify_darwin` on an arm64 macOS runner, so a release cannot be
cut from a compiler that does not reproduce itself.

The macOS leg does not cold-bootstrap from the pinned `w_darwin` seed:
a Linux job cross-compiles `arm64_darwin w.w` and hands that Mach-O to
the macOS runner as `w_darwin` before `./wbuild verify_darwin`. That
avoids depending on the previous darwin seed being able to compile the
current tree (the v0.1.0 `w_darwin` segfaulted mid-compile on macos-15
when cutting v0.2.0, while the Linux seed still cross-compiled the same
sources cleanly). The published `w-arm64-macos` asset is still the
native self-host fixpoint (`bin/wv3_darwin`).

## Assets

| Asset | Target | Built from |
|---|---|---|
| `w-x86-linux` | 32-bit x86 Linux ELF, static | `bin/wv3` |
| `w-x86_64-linux` | x86-64 Linux ELF | `bin/wv3_64` |
| `w-x86_64-windows.exe` | win64 PE | `bin/wv3_win.exe` |
| `w-wasm32-wasi.wasm` | wasm32/WASI module | `bin/wv3_wasm` |
| `w-arm64-macos` | arm64 Mach-O, self-signed | `bin/wv3_darwin` |
| `SHA256SUMS` | checksums of the above | publish job |

arm64-Linux (`w-arm64-linux` from `bin/wv3_arm64`) is not currently
published: its self-host verify needs qemu-user emulation, which made it
the slowest release leg, and the target has no consumers yet. The matrix
leg is commented out in `release.yml` with notes on the two re-enable
paths (uncomment as-is, or split across an `ubuntu-24.04-arm` runner to
verify natively). `./wbuild verify_arm64` still works locally.

## Cutting a release

1. Bump the version in **both** places, in one PR:
   - `package.wmeta` (`version X.Y.Z`)
   - `w.w` (the `--version` string, `w X.Y.Z`)
   The workflow fails a tag that disagrees with either.
2. Merge to `main`.
3. Optional but recommended before the first tag after workflow changes:
   trigger the `Release` workflow via *workflow_dispatch* on `main` — it
   builds and verifies everything but skips publishing (a dry run).
4. Tag and push:

   ```sh
   git tag vX.Y.Z
   git push origin vX.Y.Z
   ```

5. The workflow publishes the release with auto-generated notes and all
   assets. Confirm the 6 assets (five binaries and `SHA256SUMS`) are
   present.

No local `gh` calls or local builds are involved; the release is created
in CI with the workflow token.

## Seed promotion

The bootstrap seeds (`w`, `w_darwin`, and `w.exe` on Windows) are not
committed. `SEEDS` at the repo root pins a release tag, asset name, and
sha256 for each (the Linux seed `w` is the `w-x86_64-linux` asset, so
`bin/wv2` is a 64-bit compiler; `w-x86-linux` is still published for
32-bit hosts); `wbuild` / `wbuild.cmd` download a missing seed from that
release and refuse to run it on a hash mismatch. To promote a new seed
(required before seed-compiled sources may use new language syntax):

1. Land the compiler-feature PR. It must build under the *current* pinned
   seed — the release workflow bootstraps from that seed, which is the
   same constraint `./wbuild update` has always had.
2. Cut a release at that commit (previous section).
3. In a follow-up PR, bump **every** `SEEDS` line to the new tag, copying
   the sha256 values from the release's `SHA256SUMS`. Pinning all seeds
   to a single tag keeps them compiling the same sources by construction
   (this replaces the old "refresh `./w` and `./w_darwin` in the same PR"
   rule, see #128/#129).
4. Only after the `SEEDS` bump lands may seed-compiled sources use the
   new syntax.

`./wbuild update` / `update_darwin` / `update_win` still promote a locally
built fixpoint onto the (untracked) seed files for local iteration, and
`tools/promote_seed.w` still backs the old one up to `old/`. After a local
promotion — or in a stale checkout after a `SEEDS` bump — `wbuild` prints
a one-line notice that the seed differs from its pin; `rm w` (or
`w_darwin` / `w.exe`) re-downloads the pinned one.

## Seed chain

`bin/seed_chain` (`tools/seed_chain.w`, built by `./wbuild seed_chain`)
checks that a release's binaries are what its tagged source produces
when bootstrapped from the seed that tag pinned. A link is one release
asset; the tool rebuilds it and prints

```
<tag> <seed tag> <asset> <method> <expected sha256> <rebuilt sha256> MATCH|MISMATCH
```

The expected hash is the asset's line in the tag's `SHA256SUMS`. The
downloaded asset and the `SEEDS` pin, where `SEEDS` pins that asset,
must agree with it. The exit status is 1 if any link mismatched.

Run it when cutting a release and after a `SEEDS` bump, on Linux x86-64
with `git`, `tar`, `curl`, `unshare`, `mount` and `chroot`:

```sh
git fetch origin 'refs/tags/v*:refs/tags/v*'
./wbuild seed_chain
./bin/seed_chain --sudo --chain /tmp/seedchain      # as root, drop --sudo
./bin/seed_chain --sudo --asset all v0.3.0 v0.1.0 /tmp/seedchain   # one release
```

`--chain` checks every row of `SEEDS`, then follows each seed back
through the `SEEDS` file at its own tag until it reaches a seed that was
committed in a tree (written `tree` on the command line: v0.1.0 predates
`SEEDS`). The explicit form takes a tag, the tag of the seed to build
with, and a scratch directory; the tool's header lists the options. A
full `--chain` run is four links and took about four minutes on a
four-core machine. It is not part of `tests`: it needs the network and
several compiler builds. `seed_chain_test` (in `tests`) covers the
parsing and comparison logic without either.

How each asset is rebuilt:

| Asset | Method | Steps |
|---|---|---|
| `w-x86_64-linux` | `wbuild` | the tag's own `./wbuild verify_x64`, then `bin/wv3_64`, as the release leg does |
| `w-x86-linux` | `wbuild` | the tag's `./wbuild verify`, then `bin/wv3` |
| `w-wasm32-wasi.wasm` | `cross` | `bin/wv3 wasm w.w` |
| `w-arm64-linux` | `cross` | `bin/wv3_64 arm64 w.w` |
| `w-arm64-macos` | `cross` | `bin/wv3_64 arm64_darwin w.w`, on Linux |
| `w-x86_64-windows.exe` | `cross` or `cross+path` | `bin/wv3_64 win64 w.w`, on Linux, then the embedded checkout path respelled |

Three facts the tool had to be built around:

- **Release binaries embed the absolute path of their checkout.** The
  Linux ELF binaries of all three releases name every source file by
  absolute path (164 strings in v0.3.0), and since v0.3.0 the Mach-O
  and PE binaries do too; the wasm module does not. The same source
  built in another directory has a different sha256. The tool therefore builds inside a private mount namespace
  (`unshare -m`, which needs root) where the scratch tree appears at the
  runner's path: `/home/runner/work/w/w`, `/Users/runner/work/w/w` for
  the macOS asset, and `/Z/home/runner/work/w/w` for the Windows one.
  Nothing outside the scratch directory is created. `--in-place` skips
  the namespace and always reports MISMATCH.
- **The Windows path cannot exist on Linux.** The wine-hosted compiler
  records `Z:/home/runner/work/w/w/...`. The cross-build runs at
  `/Z/home/runner/work/w/w`, which has the same length, and the tool
  rewrites that prefix in the output before hashing (`cross+path`; the
  v0.3.0 binary has 164 such strings and no other difference).
- **A cross-compiler must have the target's word size.** The 32-bit
  `bin/wv2` cannot fold a constant wider than 32 bits, so its win64
  output is correct but differs from the natively hosted compiler's.
  The 64-bit fixpoint `bin/wv3_64` builds the 64-bit targets and the
  32-bit `bin/wv3` builds wasm.

The seed that built a release is the one the `SEEDS` file *at that tag*
names, which is not always the previous release: v0.2.0 and v0.3.0 were
both bootstrapped from v0.1.0's `w-x86-linux`.

### Last run: 2026-12-22

Every asset of every published release, 16 links, all MATCH:

| Tag | Seed | Assets | Result |
|---|---|---|---|
| v0.3.0 | v0.1.0 `w-x86-linux` | `w-x86_64-linux`, `w-x86-linux` (`wbuild`); `w-wasm32-wasi.wasm`, `w-arm64-macos` (`cross`); `w-x86_64-windows.exe` (`cross+path`) | 5 of 5 identical, and the three that `SEEDS` pins equal their pins |
| v0.2.0 | v0.1.0 `w-x86-linux` | the same five; the Windows binary needed no respelling | 5 of 5 identical |
| v0.1.0 | the `w` committed in the tag's tree (sha256 `a9957398...37652ad7f9`) | the same five and `w-arm64-linux`; no respelling | 6 of 6 identical |

`./bin/seed_chain --chain` covers the four links the current pins depend
on: the three v0.3.0 seeds, and v0.1.0's `w-x86-linux` from the tree
seed. As a cross-check, v0.3.0's `w-x86_64-linux` rebuilt from v0.2.0's
seed instead of v0.1.0's gave the same bytes, so the result did not
depend on which of the two seeds was used.

What the run does not show:

- The chain ends at the `w` binary committed at v0.1.0. It is the last
  of 22 commits that changed that file, each a hand-run `./wbuild
  update`. Those links are not checked, and they were built at unknown
  paths, so they may not be reproducible at all.
- The macOS and Windows binaries were not rebuilt the way the release
  built them (natively on macOS, under wine). The run shows the
  published bytes equal a Linux cross-build, which is the stronger
  statement about what they contain, but it does not exercise the
  pinned `w_darwin` or `w.exe` as seeds.
- A seed that miscompiles in a way that reproduces itself would pass.
  Rebuilding v0.3.0 from two different seeds is weak evidence against
  that, since both descend from the same tree seed.

The release workflow does not run the check yet: workflow files cannot
be changed from a cloud session. The proposed job is
`release_seed_chain.patch` in the project's `rattle-plan` files (apply
with `git apply`). It makes `publish` wait for a `seed_chain` job that
runs `--chain` and then rebuilds the binaries about to be published from
the pinned seed on a second runner.
