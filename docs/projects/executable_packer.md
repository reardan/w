# `tools/wpack`: a post-generation executable packer

Status: stage 1 implemented (2026-12-07) — a lossless, validated
**container** (`WPK1`) that packs a W-emitted executable with the
in-tree `libs/extras/compress` zlib codec and unpacks it back to a
**byte-identical** original, with full format validation and corruption
rejection. The self-extracting loader stub, the PE / Mach-O targets, and
encryption / anti-debugging / multi-layer packing are specified here as
follow-ups and are **not** implemented in this slice.

Issue: reardan/w#802 ("Post-generation PE/ELF/Mach-O packer"). The
issue requires defining the supported targets, loader/runtime behaviour,
format validation and compatibility tests *before* implementation; this
doc is that definition. The original request also mentioned encryption,
anti-debugging and multiple packing layers — those are follow-up scope,
not this slice. The size optimizer is tracked separately in #439 and is
out of scope here.

## 0. Why a packer, and why a container first

A "packer" rewrites an already-emitted executable into a smaller or
obfuscated self-contained executable that reconstructs the original
image in memory at startup and jumps to it. That is the eventual goal
(a self-extracting ELF: a tiny decompressor stub + a compressed copy of
the original program, producing one runnable file that is smaller on
disk). But a self-extracting loader is the *riskiest* part — it must
map segments, honour the original entry point and program headers, and
hand off control without a libc or dynamic loader. Getting the
container format, the compression plumbing and the validation wrong
there is expensive to debug.

So stage 1 ships the conservative half first: a **round-trip container**
that is not itself runnable but provably lossless. It exercises the
exact compression path, header layout, bounds checking and checksum
discipline the self-extracting loader will reuse, and it is testable to
byte-equality against the original. The loader stub (stage 2) then only
adds the runtime decompress-and-jump, building on a format already
proven to round-trip.

This mirrors how `libs/extras/compress` itself was staged (stored
blocks and a conformant inflater before the LZ77 encoder) — see
`docs/projects/compress.md`.

## 1. Supported targets and implementation order

The packer operates on a finished executable file as opaque bytes. The
*container* (stage 1) is format-agnostic: it round-trips any file. The
*self-extracting loader* (stage 2+) is format-specific, because it must
understand program headers / load commands to reconstruct the image.

Implementation order:

1. **ELF x86-64 Linux** — first, because it is what builds and runs
   natively in this repo's CI and on the ssh host `w`, so the
   compatibility gate (pack → unpack → *run* the result) is checkable
   here without emulation. Stage 1 (container) is done; stage 2
   (self-extracting ELF) is the next step (§3).
2. **ELF x86 (32-bit) Linux** — same backend family; a small delta on
   top of the x86-64 loader.
3. **PE (win64)** — specified, deferred. The container already
   round-trips a PE file losslessly (it is format-agnostic); only the
   self-extracting *loader* is Windows-specific and deferred to a
   follow-up.
4. **Mach-O (`arm64_darwin`)** — specified, deferred. Same as PE: the
   container round-trips it; the loader, and re-signing the packed
   output (`code_generator/macho_sign.w`), are the deferred work.

The emitters this packer consumes live in `code_generator/`: ELF in
`elf_32.w` / `elf_64.w` / `elf_dynamic.w` / `elf_all.w` (and
`elf_arm64.w`), PE in `pe_64.w`, Mach-O in `macho_64.w` /
`macho_dynamic.w` / `macho_sign.w`.

### 1.1 How a W-emitted ELF executable is laid out (stage 2 input)

`code_generator/elf_64.w` writes a static, no-interpreter ELF directly
(no assembler/linker/libc). The relevant shape for a future loader:

- A 64-byte ELF header (`e_entry` is the absolute virtual entry point,
  `e_phoff` points at the program-header table, `e_phnum` counts it).
- Program headers (`PT_LOAD` segments) describing which file ranges map
  to which virtual addresses with which permissions; W typically emits
  a small number of `PT_LOAD` segments (code, then data) at a fixed load
  base. There is no `PT_INTERP` and no dynamic section in the static
  case (`elf_dynamic.w` is the separate dynamically-linked path).
- Entry transfers straight to W-emitted machine code; there is no C
  runtime to initialise.

A stage-2 self-extracting ELF therefore needs only to: allocate/мmap the
original `PT_LOAD` virtual ranges, inflate the stored original image
into them, then `jmp` to the stored original `e_entry`. Because W
executables are static and self-contained, this is dramatically simpler
than packing a dynamically-linked glibc binary. Stage 1 does not depend
on any of this; it is recorded here so stage 2 has its starting point.

## 2. Stage 1 container format: `WPK1`

All multi-byte integers are **big-endian** (matching the byte-order
helpers in `lib/bytes.w` and the Adler-32 trailer convention in
`libs/extras/compress/zlib.w`). The container is a fixed 24-byte header
followed by one zlib stream:

```
offset  size  field
0       4     magic            = "WPK1" (0x57 0x50 0x4B 0x31)
4       4     method           = 0 (zlib/DEFLATE); other values reserved
8       4     original_length  uncompressed payload size, in bytes
12      4     payload_length   length of the zlib stream that follows
16      4     payload_crc32    CRC-32 of the payload bytes [24, 24+payload_length)
20      4     header_crc32     CRC-32 of the header bytes [0, 20)
24      ...   payload          one zlib stream (RFC 1950) of the original file
```

The payload is `zlib_compress(original, original_length, level)` from
`libs/extras/compress/zlib.w`, so it already carries a 2-byte zlib
header and a 4-byte Adler-32 of the *uncompressed* original inside the
payload. The container adds a CRC-32 over the compressed bytes and a
CRC-32 over its own header, giving three independent integrity checks
(header CRC, payload CRC, inner Adler-32). CRC-32 is
`libs/extras/compress/crc32.w`'s `crc32_of`.

`method` is a forward-compatibility slot: future codecs (raw DEFLATE,
gzip, or an encrypted layer) take new method numbers without changing
the magic; an unknown method is rejected, not guessed.

### 2.1 Format validation rules (enforced on unpack)

Unpack rejects, with a distinct error code, any container that fails
*any* of these — in this order, so a cheap check never runs after an
out-of-bounds one:

1. total length ≥ 24 (header fits) — else `WPACK_ERR_TRUNCATED`.
2. magic == "WPK1" — else `WPACK_ERR_BAD_MAGIC`.
3. `header_crc32` field equals CRC-32 of bytes [0,20) — else
   `WPACK_ERR_BAD_HEADER_CRC` (catches any header-field corruption
   before the fields are trusted).
4. `method` == 0 — else `WPACK_ERR_UNSUPPORTED_METHOD`.
5. `payload_length` ≥ 0 and `24 + payload_length == total length` — else
   `WPACK_ERR_BAD_LENGTH` (every offset is now proven in-bounds).
6. `payload_crc32` field equals CRC-32 of the payload bytes — else
   `WPACK_ERR_BAD_PAYLOAD_CRC`.
7. `zlib_decompress` of the payload succeeds (this additionally
   validates the inner Adler-32) — else `WPACK_ERR_INFLATE` (carries the
   zlib/inflate code through).
8. decompressed length == `original_length` — else
   `WPACK_ERR_LENGTH_MISMATCH`.

Only when all eight pass is the reconstructed payload returned. This
makes corruption rejection total: a single flipped bit anywhere in the
container fails at least one of checks 3, 6 or 7.

## 3. Stage 2 (next step, not in this slice): self-extracting ELF loader

Specified now so the container format above is already loader-ready:

- `wpack self-extract <elf> <out>` emits a new static ELF whose single
  code segment is a small W-written stub, and whose data carries the
  `WPK1` container of the original.
- At runtime the stub: validates the container (reusing the stage-1
  validation, §2.1), `mmap`s each original `PT_LOAD` range (parsed from
  the stored original ELF header — so the stub stores the original's
  program headers, or re-derives them from the inflated image before the
  jump), inflates the original image into place with
  `libs/extras/compress/inflate.w`, then jumps to the original
  `e_entry`.
- Because W ELF executables are static (no `PT_INTERP`, no dynamic
  relocation), no relocation fix-ups are needed; the loader is a map +
  inflate + jump.
- Compatibility gate for stage 2: `pack --self-extract` a sample, run
  the packed file *directly*, assert identical stdout/exit to the
  unpacked original.

This slice leaves stage 2 unimplemented; the container is the proven
foundation it will build on.

## 4. The `wpack` tool

`tools/wpack.w` is a **leaf** tool — nothing in `w.w`'s seed import
closure imports it, so `./wbuild verify` is not required for it (the
pack/unpack logic lives in `tools/wpack_lib.w`, imported by the CLI and
by the test). CLI:

```
wpack pack   <input> <output>   # input -> WPK1 container
wpack unpack <input> <output>   # WPK1 container -> original (validated)
```

`unpack` exits non-zero and prints the validation failure on any
corrupt or non-`WPK1` input.

## 5. Compatibility-test matrix

`tests/wpack_test.w` (lib/testing.w + lib/assert.w) asserts, over an
in-memory payload and over a real W-compiled ELF executable:

| case | asserts |
|------|---------|
| in-memory round-trip | `unpack(pack(x)) == x`, byte-for-byte, for empty / tiny / binary-with-NULs / larger payloads |
| header shape | packed output starts with `WPK1`; fields parse |
| corruption: magic | flipping a magic byte is rejected |
| corruption: header | flipping a header field byte is rejected (header CRC) |
| corruption: payload | flipping a payload byte is rejected (payload CRC / Adler / inflate) |
| truncation | a too-short container is rejected |
| real ELF round-trip (e2e target) | compile a tiny W program → ELF; `wpack pack` then `wpack unpack`; assert byte-identical to the original ELF; **run the unpacked ELF and assert its stdout** |

The e2e "run the unpacked binary" step is driven by `# wbuild: step=`
directives (compile sample, pack, unpack, run), following the
`import_root_cli_test` model in `tools/import_root_e2e.w`.

Stage 2's matrix will add: run the *packed self-extracting* file
directly and assert identical output — deferred with the loader.

## 6. Follow-up breakdown

- **Self-extracting ELF loader stub** (§3) — the next PR.
- **ELF 32-bit**, then **PE**, then **Mach-O** self-extracting loaders
  (the container already round-trips all three losslessly today).
- **Encryption layer** — a new `method` number wrapping the payload;
  needs a key-management story. Follow-up, not this slice.
- **Anti-debugging** — runtime stub concern, pairs with stage 2.
  Follow-up.
- **Multiple packing layers** — recursive containers / codec chaining
  via the `method` slot. Follow-up.
- Size **optimizer** is #439, separate.
