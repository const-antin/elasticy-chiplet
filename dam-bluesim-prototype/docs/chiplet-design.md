# Distributed GRID_N=1 chiplets

Extend the existing prototype with one reusable compiled `mkModernHeteroSystem`
worker instantiated four times at runtime coordinates (0,0), (3,0), (0,4), (3,4).
Physical chiplet size is 3x4 for GRID_N=1. Use CHIPLET_SYSTEM hardware definitions.
Extend actual Elasticy units/schedulers/routers with one-time location methods. Each process has its
own Bluesim runtime and pipe-independent Unix socket protocol; stdout remains a log.

Every worker constructs the same static `(0,0)` hierarchy. A one-time Bluespec
`set_location(x,y)` transaction updates coordinate registers throughout routers,
schedulers, handshake endpoints, and bridges. Setters propagate method arguments,
never register values through synthesized constructor arguments. This avoids
Bluesim G0058 without editing generated C++. The chiplet guards write_config/start
until location initialization. DAM sends opcode 4 at cycle 0, receives hardware
acceptance, and checks committed initialization at cycle 1. A global writer waits
for every worker's acknowledgment before publishing instructions.

Use depth-20 DAM channels for every connected data and credit sublane. Outer edges
are unconnected. Unthrottled boundary links are the initial model: no extra shared
side bandwidth allocator. This changes boundary buffering from production pipeline
FIFOs; comparisons must use the same depth-20 boundary semantics.

One global DAM writer reads packed configs generated and round-trip checked using
the production BSV instruction encoder/decoder,
broadcasts identical packed AnyGroupConfig values in order, then a common start.
Workers execute a finite configurable cycle budget independently with no runtime
global barrier. Collect completion/traffic status each cycle for post-run global
completion detection, accounting for in-flight boundary traffic and requiring a
final stable quiet suffix of at least 20 cycles. This observes quiescence; the
hardware does not expose all internal router occupancy. Assert all config
writes and start commands are accepted; malformed/unsupported programs fail clearly.

Initial workload: two 8-tile counter/printer streams crossing both mesh dimensions,
configuring all four chiplets. Validate both streams numerically, instruction count,
real boundary transfers and quiescent global completion. Reuse the worker artifact
without recompilation across runtime chiplet coordinates and repeated runs.

Protocol: little endian u32 words on a process-local Unix socket.
Hello = [0x43484c54,1,56,data_words,config_words,width,height].
Request = [opcode,config_word_count,input_count,0,ready_lo,ready_hi], followed by
config words and input records [lane, data_words payload]. Opcode 0=step,1=config,
2=start,3=shutdown,4=set_location. Opcode4 carries two config words x/y and zero
inputs/ready; location acceptance is a hardware transaction. Payloads are packed BSV bits in little endian u32 order.
Response = [magic,cycle_lo,cycle_hi,status,0,output_count,rx_lo,rx_hi], followed by
output records [lane, data_words payload]. Status bits: location initialized=1,finished=2,
active=4,config accepted=8,start accepted=16,location accepted=32. Each edge has lane0/lane1 per router.
Lane layout: left 0..7, right 8..15, top 16..21, bottom 22..27; credits add 28.

BSV receives a frame into an RWire, independently executes guarded ingress/egress
rules, then responds after reading their PulseWires. This establishes schedule
dependencies without imposing one all-ports-ready guard. No IPC on debug stdout.

Native BDPI API: chiplet_begin(data_words,config_words,width,height)->Bit192
(low64 opcode, middle64 input mask, high64 output-ready mask);
chiplet_input(lane)->Bit(SizeOf(VCDataFlit)); chiplet_output(lane,Bit(VCDataFlit));
chiplet_config()->Bit(SizeOf(AnyGroupConfig)); chiplet_end(cycle,status,rxmask,txmask).
ActionValue Bit64 chiplet_location() returns x in low32/y in high32.

## Implementation plan

- [x] Find/generate all-four-chiplet counter workload and decode round-trip check.
- [x] Build generic BSV worker and reusable single-chiplet artifact.
- [x] Implement framed socket native/Rust transport with bounds validation.
- [x] Implement multiport DAM contexts, global configuration writer and mesh wiring.
- [x] Run real 2x2 distributed hardware, verify data/completion/reuse and report cost.
- [x] Add a matching reference/checks where feasible, review, document exact limits.
