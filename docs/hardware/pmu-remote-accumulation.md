# Owner-executed accumulation

This document records the serial step 4 milestone. For the later bounded issuer
and owner pipelines, see [the pipeline design](pmu-accumulation-pipeline.md).

This extends the [local off-chip milestone](pmu-virtual-accumulation.md) to
nonparallel partials stored at neighboring PMUs. Parallel virtual traversal and
pipelined remote execution remain separate milestones.

## Execution and ordering

The issuer keeps its existing virtual cursor and captured tail. Local SRAM
updates retain the BRAM pipeline and same-address forwarding. Other updates
use one outstanding transaction per issuer. The owner resolves the virtual
mapping at admission and performs a serialized read, add, and write on SRAM or
off-chip storage. Off-chip reads and writes each require memory credits.

Update, final update, forced close, and acknowledgement are explicit NoC
operations. An ordinary update preserves stored metadata. Final updates and
forced closes carry metadata computed by the issuer; the owner's configuration
does not determine the requesting stream's semantics. A forced close adds no
payload. Completion follows writeback, and the issuer publishes its result only
after completion.

Page links use a separate channel from payloads. An update that advances the
cursor waits for a committed successor; a rewind or final update does not
require a successor. New remote leases mark their tail pending in a separate
per-page bitmap so a reused page cannot expose a stale link. Granting a lease
does not consume the link-memory write port; it can overlap publication of a
different page's link. A tail write clears the marker, and eviction copies the
effective pending state into off-chip metadata. This state belongs to the
physical page and survives owner reconfiguration. Release-on-End readers explicitly mark
their bounded final burst as not needing a successor. At a pending SRAM page
tail, the owner still waits for the final store's page-complete indication before
serving that terminal payload.

Eviction, ordinary readers, resident accumulation, and owner execution have
explicit admission arbitration. The admitted transaction retains its mapping
until writeback. Reclamation cannot release that active page. A yield cycle
after each foreign transaction permits ordinary local work to enter, and local
and foreign slow work alternate when both queues have requests.

## Bounded progress under backpressure

Issuer waiting is independent of owner execution, so two PMUs can update each
other. Each owner has request and compact completion queues sized to the number
of PMUs in its NoC domain. With one outstanding transaction per issuer, every
possible remote issuer can have a completion buffered without retaining memory
resources behind a blocked outgoing network. Local completion publication also
has separate storage and may wait for its result-token consumer.

Ordinary load responses share the NoC with updates and acknowledgements. A
separate bypass FIFO reserves one full page burst before application queues can
block those responses. At most one remote burst is outstanding: nonparallel
continuation waits for retirement, and parallel continuation waits for the
previous row's last response. Thus ordinary responses cannot occupy ingress
indefinitely ahead of an atomic acknowledgement.

A separate bypass reply slot releases the owner's BRAM response independently
of the outgoing network. Ordinary off-chip readers park between frames when
their response destination is full. A parked neighbor reader keeps its cursor
but releases the memory port, allowing updates to proceed before that reader's
consumer resumes.

## Focused tests

`test/run_pmu_virtual_accum.py` supports these additional suites:

- `remote`: resident and evicted neighbor pages, local off-chip fallback, normal
  and forced completion, one-tile and ragged partials, metadata, delayed links,
  held owner output, concurrent eviction, throttled memory credits, and
  successive configurations that reclaim and reuse remote pages.
- `reciprocal`: two real PMUs update each other, including held consumers and
  enough groups to exhaust remote leases and exercise off-chip fallback.
- `owner`: every other PMU in the default domain updates one frame; completion
  output stays blocked until all requests have been delivered. Readback checks
  every contribution, and a bounded acknowledgement drain checks that owner
  execution finished while the network was held.
- `mixed`: ordinary parallel reads and atomic updates share the network, with
  the consumer held at each position across two full bursts. A local off-chip
  variant checks that a held ordinary reader releases the memory port.
- `resident_neighbor`: the shared wide-partial fixture offers neighboring
  storage while checking sustained resident throughput and zero remote work.

The original `host` and `wide` suites remain required, as do the existing small,
retention, DAM throughput, and shuffle suites. These fixtures check scalar
simulation arithmetic and metadata, not BF16 numerical accuracy.

[Qualification evidence](../test/results/virtual-accum-owner/README.md) records
focused results and the status of the full benchmark comparisons.
