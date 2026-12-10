# Shared programmable meta datapath design

The initial four-slot proposal was superseded by the user's explicit requirement
for no internal MU payload state. The implemented design, datapath diagram,
instruction encoding and operator mapping are maintained in
[Shared meta datapath](../../shared-meta-datapath.md).

Accepted requirements: II=1 when semantics and availability permit; fixed
latency may change; approximately 1 GHz ASIC target without a timing flow;
composable controls; no MU tile/flit storage. Counter, Select and both reshapes
remain MU operations with narrow state and combinational generation.
AccumRetile shares the existing CU accumulator. Row/column append and payload
extraction are CU operations. hwsim placement and Bluespec codegen change with
that migration. All work is isolated in the paired shared-meta-datapath worktrees.
