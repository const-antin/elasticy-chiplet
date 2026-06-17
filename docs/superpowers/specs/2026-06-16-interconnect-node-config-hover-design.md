# Decoded per-node config on hover in `visualize_interconnect.py`

**Date:** 2026-06-16
**Target file:** `elasticy/visualize_interconnect.py` (single file, pure Python)

## Goal

When hovering a node in the bluespec interconnect trace visualizer, show the
**full instruction configuration** that node carries in `PackedConfigs.bsv` —
decoded into readable key/value form. E.g. hovering a node with a
`RepeatStatic` op shows its repeat `count`; a `Bufferize` op shows its `rank`;
an `AR_Linear` reader shows `tensor_shape`, `out_shape`, `stride`,
`file_path_id`, `transposed`.

## Root problem

`visualize_interconnect.py` parses `PackedConfigs.bsv` into a DAG and overlays
the bluesim flit trace. `parse_bsv_configs` (line ~39) reads each `config_N`
block, but `OPERATOR_RE` (`tagged\s+Valid\s+\(tagged\s+(Tag_\w+)\s`) captures
**only the tag name** (e.g. `Tag_RepeatStatic` → short label `"RepS"`) and
discards the config struct body that follows it:

```
io1: tagged Valid (tagged Tag_AR_Linear AR_LinearCfg{ output_idx: 0,
  tensor_shape: vecFromListPad(Cons(2, Cons(1, Cons(2, Cons(8, Nil)))), 0),
  out_shape: vecFromListPad(...), stride: vecFromListPad(...),
  transposed: False, file_path_id: 0, ragged: vecFromListPad(...) }),
```

So the data the user wants is parsed-past, not absent. The fix is to capture
and decode it, then render it on hover. No Rust / no rebuild involved.

## Design

### Part 1 — Parser: capture full config per slot

In `parse_bsv_configs`, for each operator slot (`io1`, `mu1`, `mu2`, `mu3`),
extract the entire `tagged Valid (tagged Tag_X XCfg{ ... })` block (not just
the tag). Use a **balanced-brace scan** starting at each `Tag_X` match to find
the matching close brace of `XCfg{ ... }` (regex alone cannot handle the nested
`{...}` / `Cons(...)` nesting).

Produce, per node, a new field:

```python
"configs": [
    {"slot": "io1", "tag": "AR_Linear",
     "fields": {"output_idx": 0, "tensor_shape": [2,1,2,8],
                "stride": [...], "transposed": False, "file_path_id": 0, ...}},
    ...
]
```

The existing `ops` short-tag list is left unchanged (it drives node width and
labels). `configs` is purely additive. Slots that are `tagged Invalid` are
skipped (no config to show).

### Part 2 — A small BSV-value decoder

A focused helper `decode_bsv_value(text) -> Python value` handling the
recurring BSV idioms so fields render as what is actually encoded:

- `vecFromListPad(Cons(a, Cons(b, ... Nil)), pad)` → `[a, b, ...]`
  (the trailing pad arg is dropped)
- `tagged Valid X` → decoded `X`; `tagged Invalid` → `None`
- nested `Name{ k: v, ... }` → `dict` (recursively decoded)
- `True` / `False` → `bool`; integer literals → `int`
- **raw-text fallback:** anything unrecognized is returned as its trimmed
  source string, so the decoder never throws on an unseen construct.

A companion `parse_struct_fields(body) -> dict` splits a struct body into
top-level `key: value` pairs (respecting brace/paren nesting and commas) and
runs each value through `decode_bsv_value`.

Result examples:
- `RepeatStatic` → `count: 4`
- `Bufferize` → `rank: 2`
- `AR_Linear` → `tensor_shape: [2,1,2,8] · stride: [...] · file_path_id: 25 · transposed: false`

### Part 3 — Render in tooltip + detail card

- Serialize `configs` into `nodes_json` (line ~203).
- Hover tooltip (JS, line ~530): after the `Status:` line, add a **Config**
  section — one block per slot: the `tag`, then its decoded `key: value`
  fields (arrays joined with `, `; nested dicts shown compactly).
- Detail card (JS, line ~568): render the same config block in the persistent
  card view so it is visible without hovering.

Rendering is generic over the `fields` dict — no per-operator JS knowledge — so
new operator config fields appear automatically.

## Testing

- **Unit test (pytest):** exercise `decode_bsv_value` / `parse_struct_fields` /
  `parse_bsv_configs` against a small inline `PackedConfigs.bsv` snippet
  covering `RepeatStatic`, `Bufferize`, and `AR_Linear`. Assert:
  - `vecFromListPad(Cons(2, Cons(1, Cons(2, Cons(8, Nil)))), 0)` → `[2,1,2,8]`
  - `tagged Valid 3` → `3`, `tagged Invalid` → `None`
  - `RepeatStaticCfg{ count: 4 }` → `fields["count"] == 4`
  - `BufferizeConfig{ rank: 2 }` → `fields["rank"] == 2`
  - an unrecognized construct falls back to its raw string (no exception)
- **Manual:** regenerate one real example
  (`elasticy/fabric_4x4_attention_layernorm_p1_phased/PackedConfigs.bsv`) and
  confirm a node's tooltip and card show the decoded config.

## Out of scope

- `visualize_placement.py` and `visualize_ic_utilization.py` share the same
  tag-only parser limitation. Not touched here; the decoder could be shared
  across all three as a follow-up if desired.
- No changes to trace parsing, shape reconstruction, or layout.
- No new operator semantics — only decoding what each `XCfg{...}` already
  encodes.
