# FilterLastTile dfsim Node Design

**Date:** 2026-08-03  
**Scope:** Add new FilterLastTile node to dfsim IR for sequence-length-based routing  
**Motivation:** Replace sequence-length scalars with 2-bit routing tokens for Partition, enabling position-aware tile emission (last vs. non-last)

---

## Overview

FilterLastTile is a new dfsim node that converts a stream of sequence-length scalars into expanded 2-bit encoded routing tokens. For each input sequence length `n`, it emits `n` outputs: the first `n-1` are encoded as `2'b10` (non-last), and the final output is `2'b01` (last).

**Data flow:**
```
prepack_df_sim (sequence lengths)
         ↓
   FilterLastTile node
         ↓
   2-bit routing tokens
         ↓
   Partition (routes via multi-hot encoding)
```

---

## Node Definition (nodes.rs)

Add a new `FilterLastTile` node struct to `/Users/konstantinhossfeld/git/kunle/elasticy-integrated/hwsim/src/hwsim/graph/nodes.rs`:

```rust
pub struct FilterLastTile {
    pub id: NodeId,
    pub meta: NodeMeta,
    pub input: ChannelId,   // stream of sequence-length scalars (u64 Tiles)
    pub output: ChannelId,  // stream of 2-bit encoded routing tokens
}
```

**Semantics:**
- **Input**: Single channel carrying u64 Tiles (sequence lengths). Receives a stream of scalar values serially.
- **Output**: Single channel carrying 2-bit Tiles. For each input scalar `n`, emits `n` outputs.
- **Encoding**:
  - Outputs 0 to n-2: `2'b10` (non-last)
  - Output n-1: `2'b01` (last, followed by end-of-sequence marker)

**Metadata:**
- Stores standard `NodeMeta` (context, placement_group, parallel_factor, out_shape)
- No rank field (unlike Flatten); sequence expansion is determined dynamically by input values

---

## Parser Integration (simple_step_perf_parser.rs)

In the `parse_to_nodes_graph()` function of `/Users/konstantinhossfeld/git/kunle/elasticy-integrated/hwsim/src/simple_step_perf_parser.rs`, add a case for `FilterLastTile` operations:

```rust
Operation::FilterLastTile(op) => {
    let input = get_or_create_input!(op.seq_len_id);
    let output = get_or_create_output!(operation.id, 0);
    
    let node = FilterLastTile {
        id: NodeId::new(operation.id),
        meta: NodeMeta::default(),
        input,
        output,
    };
    nodes.push(Box::new(node));
}
```

This directly generates the node from the step_perf IR protobuf, wiring sequence-length input to routing-token output.

---

## DAM Operator Attachment (prepack_df_sim.rs)

In `/Users/konstantinhossfeld/git/kunle/elasticy-integrated/hwsim/src/hwsim/passes/prepack_df_sim.rs`, add a handler for the FilterLastTile node:

```rust
GraphNode::FilterLastTile(node) => {
    let input = Self::get_operator_for_edge(node.input, ...)?;
    let op = FilterLastTile::new(input, node.id);
    attach_to_graph(op);
}
```

**DAM Operator Implementation** (new file or existing operator module):
The DAM `FilterLastTile` operator must:
1. Read each scalar from the input stream (sequence length `n`)
2. Emit `n` output Tiles:
   - First `n-1` outputs: encode as `2'b10`
   - Final output: encode as `2'b01` with end-of-sequence signal
3. Repeat for the next input scalar

---

## Downtiler Handling (downtiler.rs)

In `/Users/konstantinhossfeld/git/kunle/elasticy-integrated/hwsim/src/hwsim/passes/downtiler.rs`, add a visitor method:

```rust
fn visit_filter_last_tile(&mut self, node: &FilterLastTile) -> Box<dyn Node> {
    let input = self.visit_channel(node.input);
    let output = self.visit_channel(node.output);
    
    Box::new(FilterLastTile {
        id: node.id,
        meta: node.meta.clone(),
        input,
        output,
    })
}
```

**Semantics (identity pass-through):**
- Replicate the node based on its `parallel_factor`
- Visit and adapt input/output channels (standard channel adaptation)
- No special transformation or parameter adjustment
- Treated as a transparent node in parallel tiling

---

## Integration Points

1. **Upstream (prepack_df_sim)**: Feeds sequence-length streams into FilterLastTile
2. **Downstream (Partition)**: Receives 2-bit routing tokens and uses them to select output ports
3. **Proto**: Requires `FilterLastTile` message in `hwsim/step_perf_ir/proto/ops.proto` (if not already defined)

---

## Files to Create/Modify

| File | Change | Type |
|------|--------|------|
| `hwsim/src/hwsim/graph/nodes.rs` | Add `FilterLastTile` struct definition | Add |
| `hwsim/src/simple_step_perf_parser.rs` | Add `Operation::FilterLastTile` case in `parse_to_nodes_graph()` | Modify |
| `hwsim/src/hwsim/passes/prepack_df_sim.rs` | Add `GraphNode::FilterLastTile` handler | Modify |
| `hwsim/src/hwsim/passes/downtiler.rs` | Add `visit_filter_last_tile()` method | Modify |
| `hwsim/step_perf_ir/proto/ops.proto` | Ensure `FilterLastTile` message exists | Check/Modify |

---

## Testing Strategy

1. **Unit test in nodes.rs**: Verify node struct creation and trait implementations
2. **Integration test in simple_step_perf_parser.rs**: Parse a FilterLastTile operation from protobuf and verify node wiring
3. **DAM operator test**: Verify FilterLastTile expands a sequence length `n` into `n` outputs with correct encoding
4. **Downtiler test**: Verify parallel replication and channel adaptation
5. **End-to-end**: Run through hwsim with a graph containing FilterLastTile → Partition and verify routing behavior

---

## Success Criteria

- [ ] Node compiles and integrates with existing node types
- [ ] Parser generates FilterLastTile from step_perf IR
- [ ] DAM operator correctly expands sequence lengths into 2-bit tokens
- [ ] Downtiler replicates without breaking downstream Partition routing
- [ ] hwsim simulation produces correct routing behavior (last tile via port 0, non-last via port 1)
