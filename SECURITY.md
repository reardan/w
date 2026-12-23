# Security policy

## Reporting a vulnerability

Please report security problems privately, not in a public issue or pull
request.

Use GitHub's private vulnerability reporting: open the repository's
**Security** tab, choose **Advisories**, then **Report a vulnerability**
(direct link: <https://github.com/reardan/w/security/advisories/new>).
The report is visible only to you and the maintainers.

Include what you can of:

- the affected component (compiler, a backend, a `lib/` module, the
  release seeds or the build tooling) and the commit or release tag;
- a minimal reproducer (a `.w` source file and the command you ran);
- the impact you expect, for example a miscompile, a memory-safety bug in
  generated code or the runtime, or a tampered or mis-verified seed.

You should get an acknowledgement within a week. Fixes are developed in a
private advisory fork where possible and the advisory is published once a
fixed release is available.

## What W does and does not promise

[docs/threat_model.md](docs/threat_model.md) says what is trusted, what
`--safe`, `--profile=script` and `wvm` cells claim, how generated
binaries are hardened today, and which holes are known. Read it before
relying on W for anything that faces untrusted input.

## Supported versions

Only the latest release and `main` receive security fixes.

## Release integrity

The bootstrap seeds are pinned by sha256 in `SEEDS`, and `./wbuild`
refuses to run a downloaded seed whose hash does not match its pin. Each GitHub release also
carries a `SHA256SUMS` file covering its binaries (not yet signed).

`bin/seed_chain` rebuilds each pinned seed from the source at its tag
with the seed that tag pinned and compares the sha256
([docs/release.md](docs/release.md#seed-chain)). The last run
(2026-12-22) reproduced every binary of all three releases; the chain
ends at the seed binary committed at tag v0.1.0, which nothing verifies.
