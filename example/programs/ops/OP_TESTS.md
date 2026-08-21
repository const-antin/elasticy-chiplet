# Per-op STeP smoke tests

One minimal program per `step_py.ops` class, named `op_<snake_case>.py`.

- **Stimulus**: `LinearOffChipLoad` (lowers to **AddressReader** in hwsim)
- **Sink**: `OffChipStore` (lowers to **AddressWriter**), except `RandomOffChipStore` / dynamic stores where the op under test is the memory interface

Shared helpers live in `_op_test_common.py` (not built by `build_example_protos`).

### Tiled stream shape (not only `[1, 1, 1]`)

Use `TileStreamLayout` or presets `LAYOUT_4X1`, `LAYOUT_4X4`, etc.:

```python
from programs._op_test_common import LAYOUT_4X1, address_reader_grid, rand_matrix_for_layout

# Stream shape [1, 4, 1], tile 32×32, underlying tensor 128×32
load = address_reader_grid(seed=42, layout=LAYOUT_4X1)

# Or pass your own tensor + layout
data = rand_matrix_for_layout(seed=42, layout=LAYOUT_4X1)
load = address_reader(data, layout=LAYOUT_4X1)

# Custom grid
from programs._op_test_common import TileStreamLayout, address_reader
layout = TileStreamLayout(out_shape_tiled=(2, 3), tile_row=16, tile_col=16)
load = address_reader(rand_matrix_for_layout(layout=layout), layout=layout)
```

`op_bufferize.py` sets `STREAM_LAYOUT = LAYOUT_4X1` as an example.

## Run

```bash
export PYTHONPATH="$(pwd)/step_tl/src:$(pwd)/step_tl/src/step_py:$(pwd)/step_tl/src/sim:$(pwd)/step_tl/src/proto:$(pwd)/example:${PYTHONPATH:-}"
python3 scripts/build_example_protos.py --only op_binary_map
python3 scripts/build_and_simulate.py op_binary_map
```

Build all op tests:

```bash
python3 scripts/build_example_protos.py --only op_unary_map --only op_binary_map  # … or omit --only
```

Regenerate from template:

```bash
python3 scripts/gen_op_test_programs.py
```

## Coverage

| Program | Op |
|---------|-----|
| `address_reader.py` | passthrough AR → AW |
| `op_linear_off_chip_load.py` | `LinearOffChipLoad` |
| `op_off_chip_store.py` | `OffChipStore` |
| `op_random_off_chip_load.py` | `RandomOffChipLoad` |
| `op_random_off_chip_store.py` | `RandomOffChipStore` |
| `op_dyn_linear_off_chip_load.py` | `DynLinearOffChipLoad` |
| `op_dyn_off_chip_store.py` | `DynOffChipStore` |
| `op_linear_off_chip_load_ref.py` | `LinearOffChipLoadRef` |
| `op_expand_ref.py` | `ExpandRef` |
| `op_repeat_ref.py` | `RepeatRef` |
| `op_repeat_static.py` | `RepeatStatic` |
| `op_promote.py` | `Promote` |
| `op_promote_outer.py` | `PromoteOuter` |
| `op_binary_map.py` | `BinaryMap` |
| `op_binary_map_accum.py` | `BinaryMapAccum` |
| `op_broadcast.py` | `Broadcast` |
| `op_bufferize.py` | `Bufferize` |
| `op_streamify.py` | `Streamify` |
| `op_dyn_streamify.py` | `DynStreamify` |
| `op_parallelize.py` | `Parallelize` |
| `op_static_reassemble.py` | `StaticReassemble` |
| `op_flat_partition.py` | `FlatPartition` |
| `op_eager_merge.py` | `EagerMerge` |
| `op_flat_reassemble.py` | `FlatReassemble` |
| `op_unary_map.py` | `UnaryMap` |
| `op_accum.py` | `Accum` (`accum_fn.Add`) |
| `op_retile_col.py` | `Accum` (`accum_fn.RetileCol`) |
| `op_retile_row.py` | `Accum` (`accum_fn.RetileRow`) |
| `op_flatten.py` | `Flatten` |
| `op_reshape_pad_stream.py` | `ReshapePadStream` |
| `op_reshape.py` | `Reshape` |
| `op_retile_streamify.py` | `RetileStreamify` |
| `op_flatmap_filter_row_streamify.py` | `FlatmapFilterRowStreamify` |
| `op_flatmap_counter.py` | `FlatmapCounter` |

`MockStreamOp` is intentionally omitted: it is a compile-time subgraph placeholder and is not lowered to hwsim hardware.
