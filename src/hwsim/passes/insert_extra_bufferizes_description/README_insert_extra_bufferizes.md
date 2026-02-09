# Insert Bufferizes Pass


## Problem statement
Our reconfigurable architecture continuously schedules VSGs onto the PSGs. If |VSG| >> |PSG|, this can cause a lot of scheduling overhead due to constant re-scheduling of nodes. Scheduling takes about 50 cycles per node. One way to reduce this overhead is by inserting intermediate buffers between subgraphs of VSGs. Only once they fill up to some degree, reconfiguration would happen.

<p align="center">
  <img src="./buf.svg" alt="Buffer Diagram"/>
</p>

The broad question we're trying to solve is 
- Where does it make sense to insert these nodes? 
- What should be the criterion for a bufferize node to be full
    - This could either be a certain amount of data, 
    - Or encountering some stop token rank (= dimension end of a tensor).

## Relevant reference
- [Streaming Tensor Programs](https://arxiv.org/pdf/2511.07776). This paper contains descriptions of the nodes in our graph. 
    - Our bufferize node combines STePs "Bufferize" with a "Streamify" node. 
- Elasticy Paper draft: Please have a look at the idea of packing. Our compiler groups together VSOs into VSGs. You can choose to implement your pass either before or after packing. 
- [FIFER](https://people.csail.mit.edu/sanchez/papers/2021.fifer.micro.pdf). This paper also couples dynamic scheduling using queues (≈ Bufferize nodes), and discusses the impact of queue size. 

## Idea towards first approach (feel free to depart from this):
1. Define the total resources available in the fabric. This could look like this (but keep it symbolic, as values might change): 
    - Take the groups as described in the Elasticy paper draft. Assume 2 components of each group exist on hardware. 
        
2. Isolate subparts of the program graph that do not consume more resources than the fabric has, and guard them with a bufferize node.

## Rust source file for the pass
The starter code for the InsertExtraBufferizes pass is in:

[src/hwsim/passes/insert_extra_bufferizes.rs](../insert_extra_bufferizes.rs)

- The code emits a dot graph before and after running the pass. You'll probably want to install a dot viewer plugin and work with the visualizations.
- A set of test cases are provided and can be run directly from the file.