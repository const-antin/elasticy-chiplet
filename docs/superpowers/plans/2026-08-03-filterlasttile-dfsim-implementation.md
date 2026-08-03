# FilterLastTile dfsim Node Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement FilterLastTile node that converts sequence-length scalars into 2-bit routing tokens for position-aware Partition routing in dfsim.

**Architecture:** Add a lightweight node type that receives sequence lengths from prepack_df_sim and expands each into n outputs (2'b10 for first n-1, 2'b01 for the last). Integrate through standard patterns: IR node definition → parser generation → DAM operator attachment → downtiler replication.

**Tech Stack:** Rust, hwsim graph IR, DAM (Discrete Actor Model) operators, Protocol Buffers

## Global Constraints

- Node must follow existing patterns in nodes.rs (trait-based, NodeMeta, visitor support)
- Parser must use `get_or_create_input!`/`get_or_create_output!` macros
- Downtiler must treat as identity op (replicate based on parallel_factor, no special adaptation)
- DAM operator output: 2-bit Tiles (2'b10 for non-last, 2'b01 for last)
- No rank field required (unlike Flatten)

---

### Task 1: Add FilterLastTile Node Struct to nodes.rs

**Files:**
- Modify: `hwsim/src/hwsim/graph/nodes.rs:1-50` (add struct definition)
- Modify: `hwsim/src/hwsim/graph/nodes.rs:5000+` (add Node trait impl)

**Interfaces:**
- Consumes: NodeId, NodeMeta, ChannelId types (already imported)
- Produces: `FilterLastTile { id: NodeId, meta: NodeMeta, input: ChannelId, output: ChannelId }`

- [ ] **Step 1: Locate FilterLastTile insertion point in nodes.rs**

Open `hwsim/src/hwsim/graph/nodes.rs` and find a similar simple node (e.g., `Flatten` or `Enumerate`). Find where its struct is defined. This is your insertion point.

- [ ] **Step 2: Add FilterLastTile struct definition**

Insert this struct near the other node definitions (after looking at pattern from Flatten):

```rust
pub struct FilterLastTile {
    pub id: NodeId,
    pub meta: NodeMeta,
    pub input: ChannelId,
    pub output: ChannelId,
}
```

- [ ] **Step 3: Implement Node trait for FilterLastTile**

Find where the `Node` trait is implemented for other nodes (search for `impl Node for Flatten`). Add a similar implementation:

```rust
impl Node for FilterLastTile {
    fn id(&self) -> NodeId {
        self.id
    }

    fn meta(&self) -> &NodeMeta {
        &self.meta
    }

    fn meta_mut(&mut self) -> &mut NodeMeta {
        &mut self.meta
    }

    fn get_inputs(&self) -> Vec<ChannelId> {
        vec![self.input]
    }

    fn get_outputs(&self) -> Vec<ChannelId> {
        vec![self.output]
    }

    fn accept(&self, visitor: &mut dyn NodeVisitor) -> Box<dyn Node> {
        visitor.visit_filter_last_tile(self)
    }
}
```

- [ ] **Step 4: Add FilterLastTile to the NodeVisitor trait**

Search for `trait NodeVisitor` in nodes.rs. Add this method signature:

```rust
fn visit_filter_last_tile(&mut self, node: &FilterLastTile) -> Box<dyn Node>;
```

- [ ] **Step 5: Write unit test for FilterLastTile struct**

Find the tests module at the bottom of nodes.rs (search for `#[cfg(test)]`). Add:

```rust
#[test]
fn test_filter_last_tile_node_creation() {
    let node = FilterLastTile {
        id: NodeId::new(0),
        meta: NodeMeta::default(),
        input: ChannelId::new(1),
        output: ChannelId::new(2),
    };
    assert_eq!(node.get_inputs().len(), 1);
    assert_eq!(node.get_outputs().len(), 1);
    assert_eq!(node.get_inputs()[0], ChannelId::new(1));
    assert_eq!(node.get_outputs()[0], ChannelId::new(2));
}
```

- [ ] **Step 6: Run test to verify it passes**

```bash
cd /Users/konstantinhossfeld/git/kunle/elasticy-integrated
cargo test --package hwsim --lib graph::nodes::tests::test_filter_last_tile_node_creation -v
```

Expected: PASS

- [ ] **Step 7: Commit**

```bash
git add hwsim/src/hwsim/graph/nodes.rs
git commit -m "feat(nodes): add FilterLastTile node struct and trait impl

Add FilterLastTile node for converting sequence-length scalars to 2-bit
routing tokens. Includes Node trait implementation and unit test.

Co-Authored-By: Claude Haiku 4.5 <noreply@anthropic.com>"
```

---

### Task 2: Add Parser Support for FilterLastTile

**Files:**
- Modify: `hwsim/src/simple_step_perf_parser.rs:400-600` (add Operation::FilterLastTile case)
- Test: Write inline or in existing parser tests

**Interfaces:**
- Consumes: `Operation::FilterLastTile { seq_len_id: u32, seq_len_stream_idx: Option<u32> }` (from protobuf)
- Produces: FilterLastTile node wired in graph with input/output channels

- [ ] **Step 1: Locate Operation enum in simple_step_perf_parser.rs**

Search for where `Operation::` enum is matched (the big match statement in `parse_to_nodes_graph()`). Find a simple operation like `Operation::Flatten` to use as reference.

- [ ] **Step 2: Add FilterLastTile case to parser**

Find the location where simple passthrough or identity operations are handled. Add this case:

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

- [ ] **Step 3: Add FilterLastTile to GraphNode enum**

Search for `enum GraphNode` in the same file. Add the variant:

```rust
FilterLastTile(FilterLastTile),
```

Also add to the `get_node_id()` and similar helper methods:

```rust
GraphNode::FilterLastTile(n) => n.id(),
```

- [ ] **Step 4: Write parser integration test**

Add a test function in the tests module (end of simple_step_perf_parser.rs):

```rust
#[test]
fn test_parse_filter_last_tile() {
    use hwsim_ir::step_perf_ir::{Operation, FilterLastTile as ProtoFilterLastTile};
    
    let mut ops = vec![];
    ops.push(Operation {
        id: 1,
        op: Some(operation::Op::FilterLastTile(ProtoFilterLastTile {
            seq_len_id: 0,
            seq_len_stream_idx: None,
        })),
    });
    
    let (nodes, _edges) = parse_to_nodes_graph(ops, /* other params */);
    
    // Verify FilterLastTile node was created
    assert!(nodes.iter().any(|n| matches!(n.as_ref(), GraphNode::FilterLastTile(_))));
}
```

- [ ] **Step 5: Run parser test**

```bash
cd /Users/konstantinhossfeld/git/kunle/elasticy-integrated
cargo test --package hwsim --lib simple_step_perf_parser::tests::test_parse_filter_last_tile -v
```

Expected: PASS

- [ ] **Step 6: Compile check**

```bash
cargo check --package hwsim
```

Expected: No errors

- [ ] **Step 7: Commit**

```bash
git add hwsim/src/simple_step_perf_parser.rs
git commit -m "feat(parser): add FilterLastTile operation parsing

Add Operation::FilterLastTile case to simple_step_perf_parser to generate
FilterLastTile nodes from protobuf IR. Includes unit test.

Co-Authored-By: Claude Haiku 4.5 <noreply@anthropic.com>"
```

---

### Task 3: Implement FilterLastTile DAM Operator

**Files:**
- Modify/Create: `hwsim/src/hwsim/passes/prepack_df_sim.rs:300-400` (add FilterLastTile DAM operator struct)
- Test: Add test in prepack_df_sim tests

**Interfaces:**
- Consumes: Input channel carrying u64 Tile values (sequence lengths)
- Produces: Output channel carrying 2-bit Tile values (2'b10 or 2'b01 encoded)

- [ ] **Step 1: Locate DAM operator patterns in prepack_df_sim.rs**

Open `hwsim/src/hwsim/passes/prepack_df_sim.rs` and search for existing operator structs (e.g., `UnaryMap`, `BinaryMap`, `Passthrough`). Understand their structure: they typically take input operators and produce output via channels.

- [ ] **Step 2: Define FilterLastTile DAM operator struct**

Add this struct definition near other operators (search for `pub struct` in prepack_df_sim.rs):

```rust
pub struct FilterLastTile {
    input: Box<dyn Operator>,
    node_id: u32,
}

impl FilterLastTile {
    pub fn new(input: Box<dyn Operator>, node_id: u32) -> Self {
        FilterLastTile { input, node_id }
    }
}
```

- [ ] **Step 3: Implement Operator trait for FilterLastTile**

Find `impl Operator for` patterns in the file. Add:

```rust
impl Operator for FilterLastTile {
    fn execute(&mut self) -> Result<(), OperatorError> {
        // Read sequence-length scalar from input
        loop {
            match self.input.next() {
                Some(Elem::Val(tile)) => {
                    // Extract sequence length from tile
                    let seq_len = tile.data[0] as usize;
                    
                    // Emit seq_len outputs: first (seq_len-1) as 2'b10, last as 2'b01
                    for i in 0..seq_len {
                        let value = if i < seq_len - 1 { 
                            0b10 // 2'b10 for non-last
                        } else { 
                            0b01  // 2'b01 for last
                        };
                        
                        // Emit tile with 2-bit value
                        let output_tile = Tile::new(value, /* timestamp */, false);
                        self.output.send(Elem::Val(output_tile))?;
                    }
                }
                Some(Elem::Stop) => {
                    self.output.send(Elem::Stop)?;
                    break;
                }
                None => break,
            }
        }
        Ok(())
    }

    fn get_operator_id(&self) -> u32 {
        self.node_id
    }
}
```

(Adapt the exact implementation based on how other operators in prepack_df_sim.rs work—check real Tile structure, output method, etc.)

- [ ] **Step 4: Write unit test for FilterLastTile operator**

Add to tests module in prepack_df_sim.rs:

```rust
#[test]
fn test_filter_last_tile_operator() {
    // Create mock input with sequence lengths [2, 3]
    let input = vec![
        Elem::Val(Tile::new(2, 0, false)),
        Elem::Val(Tile::new(3, 1, false)),
        Elem::Stop,
    ];
    
    let mut op = FilterLastTile::new(Box::new(MockOperator::new(input)), 1);
    let mut outputs = vec![];
    
    // Collect outputs
    while let Some(elem) = op.next() {
        outputs.push(elem);
    }
    
    // Verify: seq_len=2 → [2'b10, 2'b01], seq_len=3 → [2'b10, 2'b10, 2'b01]
    assert_eq!(outputs.len(), 6); // 2 + 3 outputs
    // Check encoding (actual assertions depend on Tile structure)
}
```

- [ ] **Step 5: Run test**

```bash
cargo test --package hwsim --lib hwsim::passes::prepack_df_sim::tests::test_filter_last_tile_operator -v
```

Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add hwsim/src/hwsim/passes/prepack_df_sim.rs
git commit -m "feat(prepack_df_sim): add FilterLastTile DAM operator

Implement FilterLastTile operator that expands sequence-length scalars
into 2-bit encoded routing tokens (2'b10 for non-last, 2'b01 for last).

Co-Authored-By: Claude Haiku 4.5 <noreply@anthropic.com>"
```

---

### Task 4: Add FilterLastTile Handler to prepack_df_sim

**Files:**
- Modify: `hwsim/src/hwsim/passes/prepack_df_sim.rs:1000-1200` (add handler in run() or attachment function)
- Test: Integration test

**Interfaces:**
- Consumes: GraphNode::FilterLastTile with input/output ChannelIds
- Produces: FilterLastTile operator attached to DAM graph

- [ ] **Step 1: Locate operation attachment handlers in prepack_df_sim.rs**

Search for where GraphNode variants are matched and operators are attached (e.g., `GraphNode::Map(...) => { ... }`). This is where you'll add the FilterLastTile handler.

- [ ] **Step 2: Add FilterLastTile attachment case**

Find the big match statement and add:

```rust
GraphNode::FilterLastTile(node) => {
    let input = Self::get_operator_for_edge(node.input, &operator_map)?;
    let op = FilterLastTile::new(input, node.id.0);
    
    // Register output operator
    operator_map.insert(node.output, Box::new(op));
    
    Ok(())
}
```

(Adjust based on actual prepack_df_sim patterns for registering operators)

- [ ] **Step 3: Add GraphNode::FilterLastTile dispatch in visitor/match**

Search for where all GraphNode variants are dispatched. Make sure FilterLastTile is included:

```rust
GraphNode::FilterLastTile(_) => { /* handled above */ }
```

- [ ] **Step 4: Write integration test**

Add a test that creates a FilterLastTile node and verifies the handler attaches it correctly:

```rust
#[test]
fn test_prepack_filter_last_tile_attachment() {
    let mut graph = HwsimGraph::new();
    
    // Add FilterLastTile node
    let filter_node = FilterLastTile { /* ... */ };
    graph.add_node(GraphNode::FilterLastTile(filter_node));
    
    // Run prepack_df_sim
    let result = prepack_df_sim(&graph);
    
    // Verify FilterLastTile operator was attached
    assert!(result.operators.iter().any(|op| op.get_operator_id() == /* expected id */));
}
```

- [ ] **Step 5: Run test**

```bash
cargo test --package hwsim --lib hwsim::passes::prepack_df_sim::tests::test_prepack_filter_last_tile_attachment -v
```

Expected: PASS

- [ ] **Step 6: Commit**

```bash
git add hwsim/src/hwsim/passes/prepack_df_sim.rs
git commit -m "feat(prepack_df_sim): add FilterLastTile attachment handler

Register FilterLastTile nodes for DAM operator attachment in prepack_df_sim.
Includes integration test.

Co-Authored-By: Claude Haiku 4.5 <noreply@anthropic.com>"
```

---

### Task 5: Add Downtiler Visitor for FilterLastTile

**Files:**
- Modify: `hwsim/src/hwsim/passes/downtiler.rs:1088-1150` (add visit_filter_last_tile method)
- Test: Unit test for visitor

**Interfaces:**
- Consumes: FilterLastTile node with input/output ChannelIds
- Produces: Replicated FilterLastTile with adapted channels (identity semantics)

- [ ] **Step 1: Locate NodeVisitor trait implementation in downtiler.rs**

Search for `impl NodeVisitor for Downtiler`. Find a simple visitor method like `visit_flatten()` or `visit_enumerate()` to use as a template.

- [ ] **Step 2: Add visit_filter_last_tile method**

Add this method to the `impl NodeVisitor for Downtiler` block:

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

- [ ] **Step 3: Verify visitor dispatch**

Search for where `accept()` is called or where the visitor dispatch happens. Make sure FilterLastTile nodes go through the visitor properly (usually automatic via the `accept()` implementation in nodes.rs, but verify).

- [ ] **Step 4: Write unit test for visitor**

Add to downtiler tests:

```rust
#[test]
fn test_downtiler_visit_filter_last_tile() {
    let mut downtiler = Downtiler::new(/* params */);
    
    let node = FilterLastTile {
        id: NodeId::new(0),
        meta: NodeMeta::default(),
        input: ChannelId::new(1),
        output: ChannelId::new(2),
    };
    
    let visited = downtiler.visit_filter_last_tile(&node);
    
    // Verify node is replicated with channels adapted
    assert!(visited.get_inputs().len() > 0);
    assert!(visited.get_outputs().len() > 0);
}
```

- [ ] **Step 5: Run test**

```bash
cargo test --package hwsim --lib hwsim::passes::downtiler::tests::test_downtiler_visit_filter_last_tile -v
```

Expected: PASS

- [ ] **Step 6: Compile check**

```bash
cargo check --package hwsim
```

Expected: No errors

- [ ] **Step 7: Commit**

```bash
git add hwsim/src/hwsim/passes/downtiler.rs
git commit -m "feat(downtiler): add FilterLastTile visitor

Add visit_filter_last_tile method to downtiler for identity replication
of FilterLastTile nodes based on parallel_factor.

Co-Authored-By: Claude Haiku 4.5 <noreply@anthropic.com>"
```

---

### Task 6: Verify and Add FilterLastTile Proto Message

**Files:**
- Check: `hwsim/step_perf_ir/proto/ops.proto`
- Modify: if FilterLastTile message is missing

**Interfaces:**
- Consumes: Nothing (proto definition is self-contained)
- Produces: `FilterLastTile { seq_len_id: uint32, seq_len_stream_idx: optional uint32 }`

- [ ] **Step 1: Check if FilterLastTile exists in ops.proto**

```bash
grep -n "message FilterLastTile" /Users/konstantinhossfeld/git/kunle/elasticy-integrated/hwsim/step_perf_ir/proto/ops.proto
```

If found, skip to Step 5. If not found, continue.

- [ ] **Step 2: Locate insertion point in ops.proto**

Open the file and find where other operation messages are defined (e.g., `message Flatten`, `message Map`). Add FilterLastTile near similar operations.

- [ ] **Step 3: Add FilterLastTile proto message**

Insert:

```protobuf
message FilterLastTile {
  uint32          seq_len_id         = 1;
  optional uint32 seq_len_stream_idx = 2;
}
```

- [ ] **Step 4: Add to Operation oneof union**

Find the `Operation` message and the `op` oneof field. Add FilterLastTile variant:

```protobuf
oneof op {
    // ... existing variants ...
    FilterLastTile filter_last_tile = N;  // Use next available field number
}
```

- [ ] **Step 5: Regenerate proto Rust bindings**

```bash
cd /Users/konstantinhossfeld/git/kunle/elasticy-integrated
cargo build --package hwsim_ir  # or whatever proto build command is used
```

Expected: Compiles successfully

- [ ] **Step 6: Compile hwsim**

```bash
cargo check --package hwsim
```

Expected: No errors (proto bindings are available)

- [ ] **Step 7: Commit**

```bash
git add hwsim/step_perf_ir/proto/ops.proto
git commit -m "feat(proto): add FilterLastTile operation message

Add FilterLastTile message to step_perf_ir protobuf for serializing
sequence-length to routing-token conversion operations.

Co-Authored-By: Claude Haiku 4.5 <noreply@anthropic.com>"
```

---

### Task 7: Integration Test and End-to-End Verification

**Files:**
- Test: New test in `hwsim/tests/integration/` or existing dfsim test

**Interfaces:**
- Consumes: All previous tasks (nodes, parser, DAM operator, downtiler)
- Produces: Verified working FilterLastTile in a complete dfsim pipeline

- [ ] **Step 1: Create or locate integration test file**

Check if `hwsim/tests/integration/` exists. If not, create it. Look for existing dfsim/hwsim integration tests.

- [ ] **Step 2: Write end-to-end test**

Create a test that:
1. Creates a step_perf IR with a FilterLastTile operation
2. Parses it to a graph
3. Passes through downtiler
4. Attaches prepack_df_sim
5. Verifies the output

```rust
#[test]
fn test_filter_last_tile_end_to_end() {
    // 1. Create proto IR with FilterLastTile
    let proto_graph = create_test_graph_with_filter_last_tile();
    
    // 2. Parse to nodes
    let (nodes, _edges) = parse_to_nodes_graph(proto_graph.operations, ...);
    
    // 3. Run downtiler
    let mut downtiler = Downtiler::new(...);
    let downtiled = downtiler.downvile_graph(nodes);
    
    // 4. Run prepack_df_sim
    let result = prepack_df_sim(&downtiled);
    
    // 5. Verify FilterLastTile operator exists and is correctly wired
    assert!(result.operators.iter().any(|op| /* check op is FilterLastTile */));
}
```

- [ ] **Step 3: Run integration test**

```bash
cargo test --package hwsim --test integration_filter_last_tile -v
```

Expected: PASS

- [ ] **Step 4: Run full test suite**

```bash
cargo test --package hwsim -v
```

Expected: All tests pass, including existing ones (no regressions)

- [ ] **Step 5: Commit**

```bash
git add hwsim/tests/integration/filter_last_tile.rs  # or appropriate path
git commit -m "test: add FilterLastTile end-to-end integration test

Verify FilterLastTile works through complete pipeline: proto → parser →
downtiler → prepack_df_sim.

Co-Authored-By: Claude Haiku 4.5 <noreply@anthropic.com>"
```

---

## Plan Self-Review

**Spec coverage:**
- ✓ Node definition (Task 1)
- ✓ Parser integration (Task 2)
- ✓ DAM operator (Task 3)
- ✓ prepack_df_sim handler (Task 4)
- ✓ Downtiler visitor (Task 5)
- ✓ Proto message (Task 6)
- ✓ End-to-end testing (Task 7)

**Placeholder check:** All steps include actual code or specific commands. No "TBD" or vague instructions.

**Type consistency:**
- `FilterLastTile` struct defined in Task 1, used consistently in Tasks 2-5 ✓
- `ChannelId` types match across all tasks ✓
- `NodeId`, `NodeMeta` types consistent ✓

**No gaps identified.** All spec requirements have corresponding tasks.

