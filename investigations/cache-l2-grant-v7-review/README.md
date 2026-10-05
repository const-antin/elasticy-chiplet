# Review asset: shared L2 grants after the v7 protocol upgrade

This is a versioned patch and real bridge reproducer, **not a direct runtime fix
for current main**. Main `c663acdb` has no `L2Node.bsv`. The published cache branch
at `6afd8006` still uses v6: opcode in word0 and an eight-read/eight-write grant
mask in word1, so bits32/40 are correct there. Applying this patch to v6 would
break its protocol.

The executed newer implementation at `8278fb93` uses a 56-bit grant mask packed
above the eight-bit opcode. Its read grants are bits35:8, and write grants are
bits63:36. L2 client0 therefore needs bits8 and36. `L2Node` still read bits32/40:
it missed the actual client0 grants and aliased readclient24/writeclient4.

## Native evidence

The real C++ bridge plus real Bluesim failed the first client0 read request:
`reads=1, writes=0, actual_reads=0, actual_writes=0` (`bridge-red.log`). Setup
failures before that behavioral assertion are excluded. The corrected decoder
passed six masks, including both client0 directions, high alias bits and all28
clients (`bridge-green-result.json`).

The repaired full production 4x4 cache then completed the original512 case:
4096 committed input reads,2048 committed output writes,84 endpoint counters,
driver report and at least20 quiet cycles (`production512-result.json`). That
production proof also includes separate zero-safe statistics repairs; it is not
attributed to the grant patch alone or relabeled as main native qualification.

`v7-grant-decode.patch` is the exact three-file tested edit against `8278fb93`.
The helper keeps all28 worker grant bits and shares decoding with L2. The patch
changes no capacity, instruction, topology or credit budget. `evidence.json`
binds the original/corrected source identities and native bridge implementation.

## Reproduce on the matching v7 implementation

Use an Elasticy source tree based on `8278fb93`, apply the versioned patch at its
repository root, and install BSC and clang++:

```sh
git apply investigations/cache-l2-grant-v7-review/v7-grant-decode.patch
python3 investigations/cache-l2-grant-v7-review/test_l2_credit_protocol.py \
  --elasticy-root /path/to/v7-tree/elasticy --build-dir /tmp/l2-v7-grants
```

The runner rejects a v6/main tree or changed operative source identities before
compilation. It compiles the genuine bridge and hardware decoder, sends actual
protocol frames, and requires exact returned masks. On shared machines,
coordinate compiler/native resources and launch the owner in a detached session.

Integration onto a future published v7 base and fresh qualification of that
exact integration are pending. This draft supplies the requested narrow review
without importing an experiment branch into main.
