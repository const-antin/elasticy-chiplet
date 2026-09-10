# DAM enqueue readiness

The readiness API is committed in
[const-antin/DAM-RS](https://github.com/const-antin/DAM-RS/commit/73e2b10793e45921829f959a700e73cc8118b03e)
at `73e2b10793e45921829f959a700e73cc8118b03e` (branch `enqueue-readiness`).
Its upstream base is `8771934ce6074bea0d8d901cf787aae8983ae42e`.
`setup_dam.py` clones the fork and checks out the exact commit; no patch is applied.

```rust
use dam::channel::EnqueueStatus;
match sender.enqueue_status(&time) {
    EnqueueStatus::Ready => { /* enqueue at this tick */ }
    EnqueueStatus::Full => { /* hardware output cannot transfer this cycle */ }
    EnqueueStatus::Pending => { /* let the receiver progress, then query again */ }
    EnqueueStatus::Closed => { /* endpoint has terminated */ }
}
```

`Sender::enqueue_status(&TimeManager)` does not advance time, park, or wait for
receiver progress. It can drain returned-credit metadata and cache the next future
credit. It runs only on the owning sender context, as with existing channel APIs.
`SendAdapter` delegates the same method.

`Ready` proves capacity at the current tick. An immediate enqueue at the same tick
cannot wait for capacity, although a concurrently closing receiver can still cause
`EnqueueError::Closed`. Multiple readiness queries do not reserve or consume slots.
`Full` proves no current-tick capacity; future credits include configured response
latency. `Pending` means receiver progress is too far behind to prove absence of a
credit. It must not be converted to a simulated stall or a clock increment, since
that would make cycle behavior depend on OS scheduling. Allow peer execution and
retry, or use an explicit cycle protocol to establish the necessary peer progress.

After reading the receiver's time lower bound with the existing acquire semantics,
the implementation inspects its credit queue. If that lower bound plus response
latency is strictly greater than the current tick, no unseen current-tick credit
can exist. Equality is insufficient: the receiver can still dequeue at its current
tick. Therefore equality without a queued credit returns `Pending`.

Both bounded channel flavors share this query. The acyclic blocking path now
retains future credits inspected by the query and decrements its outstanding-send
counter when consuming a credit, allowing readiness and blocking APIs to mix.
Forward latency, returned-capacity latency, and TimeManager semantics are unchanged.
An atomic receive-endpoint closure flag makes closure observable even when capacity
remains and on unbounded channels. Void channels remain `Ready`; terminated senders
report `Closed`; querying an uninitialized sender panics like its other operations.

## Validation

The focused cyclic/acyclic tests failed first because the API did not exist.
Four new tests exercise both bounded flavors, repeated queries, unknown peer
progress, next-cycle returned capacity, configurable three-cycle response latency,
depth-20 full/drain/refill, mixing blocking and nonblocking APIs, unbounded channels,
void channels, terminated senders, and closure with unused capacity.

Run:

```sh
CARGO_TARGET_DIR="$PWD/target-dam" cargo test --offline \
  --manifest-path dam/Cargo.toml --no-default-features --features os-threads
```

The complete OS-thread suite passes: 14 unit tests, 4 channel integration tests,
1 error-propagation test, and 1 documentation test. Initially uncached Criterion
dependencies needed downloading; subsequent runs use offline mode. The upstream
crate emits existing warnings about parentheses, deprecated context APIs, dead
code, and missing documentation.

The four focused readiness tests also pass with
`--features os-threads,unbounded-channels`, validating logical bounds when the
underlying queues are physically unbounded. Coroutine execution was not tested.
Before publication, `git diff --check` and reverse applicability of the original
prototype patch passed. The fork commit replaces that patch as the source of truth.
