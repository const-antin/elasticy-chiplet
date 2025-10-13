# Summary: Exporting Qwen3 MoE Models with torch.export

## Your Question
> "Would there be a way where I can replace the `Qwen3MoeSparseMoeBlock` in `Qwen3MoeDecoderLayer` with the `Qwen3MoeSparseMoeBlockExportable`?"

**Answer: Yes! Multiple ways provided below.**

---

## Quick Solution

The easiest way to export `Qwen3MoeDecoderLayer` with exportable MoE:

```bash
# Run the new test function
pytest test_pytorch/test_custom_op.py::test_qwen3_decoder_layer_exportable -s
```

This will:
- ✓ Create a decoder layer with exportable MoE block
- ✓ Export it successfully
- ✓ Print all ATen ops
- ✓ Save PNG and SVG visualizations

---

## The Three Approaches

### 1. **Monkey Patching** (Used in test function)

Temporarily replace the class in the module:

```python
import transformers.models.qwen3_moe.modeling_qwen3_moe as qwen3_module

# Save original
original = qwen3_module.Qwen3MoeSparseMoeBlock

# Replace
qwen3_module.Qwen3MoeSparseMoeBlock = Qwen3MoeSparseMoeBlockExportable

# Create decoder layer (uses exportable MoE)
decoder_layer = Qwen3MoeDecoderLayer(config, layer_idx=0)

# Restore original
qwen3_module.Qwen3MoeSparseMoeBlock = original
```

**Pros:** Simple, works with existing code
**Cons:** Global state change (but restored in finally block)

### 2. **Context Manager** (Recommended)

Clean, automatic restoration:

```python
from test_pytorch.decoder_layer_exportable import UseExportableMoE

with UseExportableMoE():
    # Any decoder layer created here uses exportable MoE
    decoder_layer = Qwen3MoeDecoderLayer(config, layer_idx=0)

# Automatically restored after exiting context
```

**Pros:** Clean, automatic cleanup, no manual restoration
**Cons:** Requires importing context manager

### 3. **Helper Functions** (Most Flexible)

Use provided utilities:

```python
from test_pytorch.decoder_layer_exportable import (
    create_exportable_decoder_layer,      # Create new
    replace_moe_in_decoder_layer,         # Modify existing
)

# Option A: Create new exportable decoder layer
decoder_layer = create_exportable_decoder_layer(config, layer_idx=0)

# Option B: Replace MoE in existing layer
existing_layer = Qwen3MoeDecoderLayer(config, layer_idx=0)
decoder_layer = replace_moe_in_decoder_layer(existing_layer, config)
```

**Pros:** Flexible, can work with existing layers
**Cons:** Requires more imports

---

## Files Created

### Core Implementation
1. **`moe_wrapper_exportable.py`**
   - `Qwen3MoeSparseMoeBlockExportable` - Export-friendly MoE block
   - Avoids data-dependent control flow

2. **`decoder_layer_exportable.py`**
   - `UseExportableMoE` - Context manager
   - `create_exportable_decoder_layer()` - Helper function
   - `replace_moe_in_decoder_layer()` - Helper function
   - `Qwen3MoeDecoderLayerExportable` - Wrapper class

### Test Functions
3. **`test_custom_op.py`** (updated)
   - `test_qwen3_aten_exportable()` - Export MoE block only
   - `test_qwen3_aten_compile()` - Use torch.compile (handles data-dependent flow)
   - `test_qwen3_decoder_layer_exportable()` - **NEW: Export full decoder layer**

### Documentation
4. **`README_MoE_Export.md`** - Detailed explanation of the problem
5. **`USAGE_EXAMPLES.md`** - Six different usage examples
6. **`SUMMARY.md`** - This file

---

## How It Works

### The Problem
`Qwen3MoeSparseMoeBlock` contains data-dependent control flow:

```python
# Line 249-250 in modeling_qwen3_moe.py
expert_hit = torch.greater(expert_mask.sum(dim=(-1, -2)), 0).nonzero()
for expert_idx in expert_hit:  # ← Data-dependent loop!
```

The loop count depends on runtime data → `torch.export` fails

### The Solution
`Qwen3MoeSparseMoeBlockExportable` removes data-dependent loop:

```python
# Process all experts unconditionally (static loop)
for expert_idx in range(self.num_experts):
    # Mask out unused experts
    token_uses_expert = expert_mask[:, :, expert_idx].sum(dim=1) > 0
    # ... compute with masking
```

Fixed loop count → `torch.export` succeeds!

### Integration
When you create `Qwen3MoeDecoderLayer`, it instantiates `Qwen3MoeSparseMoeBlock` internally:

```python
# In Qwen3MoeDecoderLayer.__init__:
self.mlp = Qwen3MoeSparseMoeBlock(config)  # ← This gets called
```

By monkey patching the module, we intercept this creation and substitute our exportable version.

---

## Testing

Run any of these tests:

```bash
# Test MoE block only
pytest test_pytorch/test_custom_op.py::test_qwen3_aten_exportable -s

# Test with torch.compile (handles data-dependent flow)
pytest test_pytorch/test_custom_op.py::test_qwen3_aten_compile -s

# Test full decoder layer (NEW!)
pytest test_pytorch/test_custom_op.py::test_qwen3_decoder_layer_exportable -s
```

All tests will:
- Print ATen ops to console
- Show graph structure in tabular format
- Save PNG and/or SVG visualizations

---

## Example Output

When you run `test_qwen3_decoder_layer_exportable`, you'll see:

```
✓ Created Qwen3MoeDecoderLayer with exportable MoE block
  MoE block type: Qwen3MoeSparseMoeBlockExportable

===== Attempting torch.export with Qwen3MoeDecoderLayer =====
✓ Export succeeded!

===== ATen Ops in Exported Decoder Layer =====
<built-in function add>
<built-in function mul>
torch.ops.aten.addmm.default
torch.ops.aten.bmm.default
...
======================================
Total ATen Ops: 45

✓ Saved decoder layer graph as qwen3_decoder_layer_1013_123456.png
✓ Saved decoder layer graph as qwen3_decoder_layer_1013_123456.svg

✓ Restored original Qwen3MoeSparseMoeBlock class
```

---

## Key Differences

| Aspect | Original MoE | Exportable MoE |
|--------|--------------|----------------|
| Control Flow | Data-dependent loop | Static loop |
| torch.export | ❌ Fails | ✓ Works |
| torch.compile | ✓ Works | ✓ Works |
| Efficiency | Only computes active experts | Computes all, masks unused |
| Correctness | Exact | Mathematically equivalent |

---

## Input Requirements for Decoder Layer

```python
# Required inputs
hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)
position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)

# Export
exported_program = export(
    decoder_layer,
    (hidden_states,),
    kwargs={"position_ids": position_ids}
)
```

**Note:** `position_ids` is required in kwargs!

---

## Next Steps

1. **Try the test function first:**
   ```bash
   pytest test_pytorch/test_custom_op.py::test_qwen3_decoder_layer_exportable -s
   ```

2. **Verify the PNG/SVG output** looks correct

3. **Choose your preferred integration method** from the usage examples

4. **If you need to export the full model** (multiple layers), you can extend this approach:
   ```python
   with UseExportableMoE():
       model = Qwen3MoeForCausalLM(config)
       # Export full model
   ```

---

## Troubleshooting

**Q: Export still fails with data-dependent error**
A: Make sure you're using the monkey patching/context manager BEFORE creating the decoder layer

**Q: How do I verify the MoE was replaced?**
A: Check the type: `print(type(decoder_layer.mlp).__name__)` should show `Qwen3MoeSparseMoeBlockExportable`

**Q: Can I export the full Qwen3MoeForCausalLM model?**
A: Yes! Use the same monkey patching approach, but be aware the graph will be very large

**Q: Do the outputs match exactly?**
A: They should be mathematically equivalent. Small numerical differences (<1e-6) may occur due to floating point operation ordering

---

## Resources

- [test_custom_op.py:273](test_custom_op.py#L273) - Full decoder layer test function
- [decoder_layer_exportable.py](decoder_layer_exportable.py) - Helper utilities
- [USAGE_EXAMPLES.md](USAGE_EXAMPLES.md) - Six different usage patterns
- [README_MoE_Export.md](README_MoE_Export.md) - Detailed problem explanation
