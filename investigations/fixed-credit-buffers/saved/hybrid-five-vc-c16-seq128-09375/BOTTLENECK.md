# Remaining bottleneck: shared physical links

The former fallback-credit restriction has been removed from the critical g129→g123 connection: all 2340 window data injections use a private path. Its transport latency remains about 13.063 cycles, destination wait is exactly 1 cycle, and source staging is exactly 1 cycle. The gain comes from pipelining the long path, not making it physically shorter.

The next hard constraint is physical link bandwidth. Committed flit transfers in the 5000-cycle window:

| Directed link | Transfers | Utilization | Flow breakdown |
|---|---:|---:|---|
| (1,4)→(1,5) | 5000 | 100% | g129→128:2342; g112→115:2341; g114→120:299; g9→17:18 |
| (2,5)→(2,4) | 4986 | 99.72% | g116→129:2343; g128→129:2339; g120→121:304 |
| (7,7)→(7,6), (7,6)→(7,5), (7,5)→(7,4) | 4982 each | 99.64% | g25→107:4694; g25→110:288 |

These counts include all transferred flit types. The first link has no idle cycle at all. Scaling the same traffic mix from .9375 to 1.0 would require 1.0667 transfers/cycle there, which is impossible on a one-transfer-per-cycle link. Uniformly scaled traffic would need at least 6.25% less load on that link, or an equivalent reroute. Other near-saturated links also need attention; fixing one alone is insufficient.

The g129 context-emission spacing averages 34.145 cycles. Feedback is the latest operand for all 2339 measured updates (including 250 ties); the other operands never arrive later. The Select delay remains exactly 7 cycles. This points to congested feedback transport and coupled output backpressure, rather than an independently late operand branch. It does not establish that every remaining stall has a single cause.

## Best next program-only experiments

1. Separate g112→g115 traffic from the southbound g129→g128 feedback path. It consumes 2341 of the bottleneck's 5000 slots. A legal relocation of g112/g115 or the feedback pair could remove that overlap; placement compatibility and downstream routes must be checked.
2. Separate g116→g129 and g128→g129 where they currently share the northbound (2,5) link; avoid merely moving congestion from one feedback direction to the other.
3. Split the g25 branches earlier: g25→g107 and g25→g110 share three nearly full northbound links. Reposition a branch destination or legally pack the branching/repetition work to reduce shared-link traffic.

Another VC cannot increase these physical links' one-flit-per-cycle capacity. Additional contexts likewise cannot remove this bandwidth ceiling. These are placement hypotheses, not implemented speedups.

Trace bookkeeping excludes time-zero generated-method calls, which occur before reset/socket startup and contain uninitialized sentinel keys. All post-startup events map to program edges and matched event prefixes pass ordering checks. Raw logs are preserved. This is an intentionally capped experiment, so unmatched outstanding tails are expected.
