# Historical pull request: const-antin/elasticy-compiler #1

<pre>Updated to support dynamic tile sizes</pre>

This is a historical archive, not an active pull request. Original authorship and dates are retained; archived text is quoted as data.

Original: https://github.com/const-antin/elasticy-compiler/pull/1

Author: gina7484  
State: merged  
Created: 2025-10-02T18:27:46Z  
Updated: 2025-10-02T18:27:58Z  
Closed: 2025-10-02T18:27:58Z  
Merged: 2025-10-02T18:27:58Z

## Description

<pre>Things changed

1. Delete stepir &amp; Dependencies in `build.rs`
	* This is a repo that's not being used but makes the build fail due to the dependencies in certain files.

2. `step_perf_ir`
	* Updated to point to the latest protobuf definition with tile sizes included for each op.

3. 'src/simple_step_perf_parse.rs`
	* changed node names to reflect the changed in the profobuf schema
		* `OffChipLoad` =&gt; `LinearOffChipLoad`
		* `DynOffChipLoad` =&gt; `LinearOffChipLoadRef`
	
4. `node.rs`
	* change the `tile_size` field into a `Option&lt;[SymTileSize;2]&gt;` data type.

5. 'src/simple_step_perf_parse.rs`
	* Instantiate the node using `new_with_tile_size`

6. Push Transpose pass
	* Change the part that swaps tile row and column shape.
	
7. Added `ExpandRef`
	* We currently can only to broadcast along static dimensions with RepeatStatic.
	* I added `ExpandRef`. The semantics of the node can be found in [step_tl](https://github.com/stanford-ppl/step_tl/blob/f13e483193770cf977f609190fc1734e644c2766/src/step_py/ops.py#L737).
	* The rationale for adding `ExpandRef` is because `ExpandRef` + `Reshape`/`Promote` has a better expressiveness compared to `RepeatRef` + `Flatten`. This is because `RepeatRef` combines the logic of expanding a specific dimension with adding a new dimension where the new dimension is only limited to come in the inner dimension. However, the limited expressiveness of `RepeatRef` compared to `ExpandRef` occurs only when dealing with dynamic dimensions. Therefore, we can use the `RepeatStatic` as it is to serve as a syntactic sugar for `ExpandStatic` + `Reshape` for static dimensions.
	* TODO: However, I haven't added a Bluespec node for this, so the codegen in `ConvertToStaticBluespecPass` has to be updated accordingly after writing the Bluespec implementation. When implementing the Bluespec version, the desired behavior of the node is described in the [STeP Rust simulator](https://github.com/gina7484/step-perf/blob/12131bc9260c3daeeb7270a2cdfa1b26ec41dc3f/src/operator/expand.rs#L39).

8. Downtiling logic
	* In general, I changed the logic to work when dynamic tiles are introduced. However, there are also related changed made for each node, which I documented below. 
	* Map
		* Element-wise: Changed the logic for broadcasting scalars to match the stream shape
		* Matmul: Set the `size` field as `None`. This is because we don't know the size for dynamically sized buffers and this field is not used at all in the lowering process.
	* Partition
		* The tile size for the select stream was initially [1,1], so changed it to be [1,E] where E is the numebr of experts (= length of the multihot).
		* However, currently it will only work for cases where `E &lt;= (hardware tile size)`. We will revisit this later when we have to test with implementations using `Partition` with a larger fanout.
		
</pre>

## Conversation comments

## Reviews

## Inline review comments

## Events

- 2025-10-02T18:27:58Z — gina7484 — merged

- 2025-10-02T18:27:58Z — gina7484 — closed

## Raw data and patches

- [comments.json](comments.json)
- [commits.json](commits.json)
- [events.json](events.json)
- [files.json](files.json)
- [patch-provenance.json](patch-provenance.json)
- [pull.json](pull.json)
- [review-comments.json](review-comments.json)
- [reviews.json](reviews.json)
- [source.diff](source.diff)
- [source.patch](source.patch)


`source.diff` is a binary-capable, full-index merge-base-to-head diff. `source.patch` contains commit patches for the same range. `patch-provenance.json` records exact source SHAs. Original JSON preserves additional metadata.

## Detailed timeline

- 2025-09-29T16:14:30Z — Gina Sohn — committed
- 2025-09-29T17:56:11Z — Gina Sohn — committed
- 2025-09-29T20:13:23Z — Gina Sohn — committed
- 2025-09-29T20:13:58Z — Gina Sohn — committed
- 2025-09-30T23:21:58Z — Gina Sohn — committed
- 2025-10-01T22:23:20Z — Gina Sohn — committed
- 2025-10-02T00:05:09Z — Gina Sohn — committed
- 2025-10-02T04:08:11Z — Gina Sohn — committed
- 2025-10-02T04:12:04Z — Gina Sohn — committed
- 2025-10-02T09:57:41Z — Gina Sohn — committed
- 2025-10-02T18:27:58Z — gina7484 — merged
- 2025-10-02T18:27:58Z — gina7484 — closed

## Additional archive data

- [detail.json](detail.json)
- [timeline.json](timeline.json)
- [commit-history.json](commit-history.json)
- [github.patch](github.patch)
- [github.diff](github.diff)

`commit-history.json` contains every commit in the recorded merge-base-to-head range, including raw Git author/committer timestamps and messages. GitHub PR commit collections may cap at 250; local history supplies the complete record.
