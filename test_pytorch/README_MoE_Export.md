# Qwen3 MoE Export Guide

## Problem Summary

When trying to export `Qwen3MoeSparseMoeBlock` using `torch.export`, you encounter this error:

```
torch._dynamo.exc.UserError: Consider annotating your code using torch._check*().
Could not extract specialized integer from data-dependent expression u0
```

### Root Cause

The error occurs in the `forward()` method of `Qwen3MoeSparseMoeBlock` at line 249-250:

```python
expert_hit = torch.greater(expert_mask.sum(dim=(-1, -2)), 0).nonzero()
for expert_idx in expert_hit:  # <-- Problem: data-dependent loop!
    expert_layer = self.experts[expert_idx]
    ...
```

**Why it fails:**
- `expert_hit` contains indices of which experts were selected
- The **loop count depends on runtime input data** (which experts get tokens)
- `torch.export` requires static control flow that can be determined at trace time
- This is a fundamental limitation of `torch.export`

**Why `Qwen3MoeMLP` works:**
- It has no data-dependent control flow
- Just a straightforward sequence: `gate_proj → activation → up_proj → multiply → down_proj`

## Solutions

### Solution 1: Use `torch.compile` (Recommended)

`torch.compile` is more flexible and handles data-dependent control flow:

```python
from test_pytorch.test_custom_op import test_qwen3_aten_compile

# This will work!
compiled_moe = test_qwen3_aten_compile()
```

**Pros:**
- Works with original code (no modifications needed)
- Better performance optimizations
- Recommended by PyTorch for most use cases

**Cons:**
- Different API than `torch.export`
- Less strict about what can be compiled

### Solution 2: Use Export-Friendly Wrapper

Use the provided `Qwen3MoeSparseMoeBlockExportable` wrapper that refactors the computation:

```python
from test_pytorch.test_custom_op import test_qwen3_aten_exportable

# This exports successfully!
exported_program = test_qwen3_aten_exportable()
```

**How it works:**
- Processes **all experts unconditionally** (no data-dependent loop)
- Uses masking to zero out unused expert outputs
- Mathematically equivalent to the original

**Pros:**
- Compatible with `torch.export`
- Produces static computation graph

**Cons:**
- Computes all experts even if not selected (less efficient)
- Requires maintaining a separate implementation

### Solution 3: Wait for PyTorch Improvements

PyTorch is actively working on better support for data-dependent patterns in export.

## Code Examples

### Example 1: Using torch.compile

```python
import torch
from transformers import AutoConfig
from transformers.models.qwen3_moe.modeling_qwen3_moe import Qwen3MoeSparseMoeBlock

model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"
config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)

moe_block = Qwen3MoeSparseMoeBlock(config)
moe_block.eval()

# Compile the model
compiled_moe = torch.compile(moe_block, backend="inductor")

# Use it normally
dummy_input = torch.randn(1, 1, config.hidden_size)
output = compiled_moe(dummy_input)
```

### Example 2: Using Export-Friendly Wrapper

```python
import torch
from transformers import AutoConfig
from transformers.models.qwen3_moe.modeling_qwen3_moe import Qwen3MoeSparseMoeBlock
from test_pytorch.moe_wrapper_exportable import Qwen3MoeSparseMoeBlockExportable
from torch.export import export

model_name = "Qwen/Qwen3-30B-A3B-Instruct-2507"
config = AutoConfig.from_pretrained(model_name, trust_remote_code=True)

# Create original and copy weights
original = Qwen3MoeSparseMoeBlock(config)
exportable = Qwen3MoeSparseMoeBlockExportable.from_pretrained_moe_block(original, config)
exportable.eval()

# Export successfully!
dummy_input = torch.randn(1, 1, config.hidden_size)
exported_program = export(exportable, (dummy_input,))

# Analyze the graph
gm = exported_program.graph_module
gm.graph.print_tabular()
```

## Input Shapes for Decoding

For simulating the **decoding phase** (token-by-token generation):

```python
batch_size, seq_length, hidden_size = 1, 1, config.hidden_size
dummy_input = torch.randn(batch_size, seq_length, hidden_size)
```

For simulating the **prefill phase** (processing input prompt):

```python
batch_size, seq_length, hidden_size = 1, 128, config.hidden_size  # 128-token prompt
dummy_input = torch.randn(batch_size, seq_length, hidden_size)
```

## Key Differences Between Implementations

| Aspect | Original | Exportable Wrapper |
|--------|----------|-------------------|
| Control Flow | Data-dependent loop | Static loop over all experts |
| Efficiency | Only computes active experts | Computes all experts, masks results |
| torch.export | ❌ Fails | ✓ Works |
| torch.compile | ✓ Works | ✓ Works |
| Maintenance | Single source of truth | Requires keeping in sync |

## Recommendation

**For your use case:**
1. If you need `torch.export` specifically: Use the exportable wrapper
2. If you just need graph capture/optimization: Use `torch.compile`
3. For production deployment: `torch.compile` is generally preferred

## Files Created

1. `moe_wrapper_exportable.py` - Export-friendly MoE implementation
2. `test_custom_op.py` - Updated with both test functions:
   - `test_qwen3_aten_compile()` - Uses torch.compile
   - `test_qwen3_aten_exportable()` - Uses exportable wrapper
   - `test_qwen3_aten()` - Original (will fail for MoE)

## References

- [PyTorch Export Documentation](https://pytorch.org/docs/main/export.html)
- [Data-Dependent Control Flow Issue](https://pytorch.org/docs/main/generated/exportdb/index.html#constrain-as-size-example)
- [torch.compile vs torch.export](https://pytorch.org/docs/main/torch.compiler_faq.html)
