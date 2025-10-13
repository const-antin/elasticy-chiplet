# Usage Examples: Exporting Qwen3 MoE Models

This guide shows different ways to export `Qwen3MoeDecoderLayer` with the exportable MoE block.

## Quick Start

The simplest way is to run the provided test function:

```bash
pytest test_pytorch/test_custom_op.py::test_qwen3_decoder_layer_exportable -s
```

This will:
- Export the full decoder layer
- Print all ATen ops
- Save PNG and SVG visualizations

## Method 1: Using the Test Function

```python
from test_pytorch.test_custom_op import test_qwen3_decoder_layer_exportable

# Export and visualize the decoder layer
exported_program = test_qwen3_decoder_layer_exportable()
```

## Method 2: Monkey Patching (Manual)

Replace the MoE class temporarily:

```python
import torch
from torch.export import export
from transformers import AutoConfig
from transformers.models.qwen3_moe.modeling_qwen3_moe import Qwen3MoeDecoderLayer
import transformers.models.qwen3_moe.modeling_qwen3_moe as qwen3_module
from test_pytorch.moe_wrapper_exportable import Qwen3MoeSparseMoeBlockExportable

# Load config
config = AutoConfig.from_pretrained("Qwen/Qwen3-30B-A3B-Instruct-2507", trust_remote_code=True)

# Save original class
original_class = qwen3_module.Qwen3MoeSparseMoeBlock

try:
    # Replace with exportable version
    qwen3_module.Qwen3MoeSparseMoeBlock = Qwen3MoeSparseMoeBlockExportable

    # Create decoder layer (will use exportable MoE)
    decoder_layer = Qwen3MoeDecoderLayer(config, layer_idx=0)
    decoder_layer.eval()

    # Prepare inputs
    batch_size, seq_length = 1, 1
    hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)
    position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)

    # Export!
    exported_program = export(
        decoder_layer,
        (hidden_states,),
        kwargs={"position_ids": position_ids}
    )

    print("✓ Export succeeded!")

finally:
    # Restore original class
    qwen3_module.Qwen3MoeSparseMoeBlock = original_class
```

## Method 3: Using Context Manager (Cleanest)

```python
import torch
from torch.export import export
from transformers import AutoConfig
from transformers.models.qwen3_moe.modeling_qwen3_moe import Qwen3MoeDecoderLayer
from test_pytorch.decoder_layer_exportable import UseExportableMoE

# Load config
config = AutoConfig.from_pretrained("Qwen/Qwen3-30B-A3B-Instruct-2507", trust_remote_code=True)

# Use context manager - automatically restores original class
with UseExportableMoE():
    decoder_layer = Qwen3MoeDecoderLayer(config, layer_idx=0)
    decoder_layer.eval()

    # Prepare inputs
    batch_size, seq_length = 1, 1
    hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)
    position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)

    # Export
    exported_program = export(
        decoder_layer,
        (hidden_states,),
        kwargs={"position_ids": position_ids}
    )

print("✓ Export succeeded!")
# Original class is automatically restored here
```

## Method 4: Using Helper Function

```python
import torch
from torch.export import export
from transformers import AutoConfig
from test_pytorch.decoder_layer_exportable import create_exportable_decoder_layer

# Load config
config = AutoConfig.from_pretrained("Qwen/Qwen3-30B-A3B-Instruct-2507", trust_remote_code=True)

# Create exportable decoder layer
decoder_layer = create_exportable_decoder_layer(config, layer_idx=0)
decoder_layer.eval()

# Prepare inputs
batch_size, seq_length = 1, 1
hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)
position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)

# Export
exported_program = export(
    decoder_layer,
    (hidden_states,),
    kwargs={"position_ids": position_ids}
)

print("✓ Export succeeded!")
```

## Method 5: Replace MoE in Existing Layer

If you already have a decoder layer and want to make it exportable:

```python
import torch
from torch.export import export
from transformers import AutoConfig
from transformers.models.qwen3_moe.modeling_qwen3_moe import Qwen3MoeDecoderLayer
from test_pytorch.decoder_layer_exportable import replace_moe_in_decoder_layer

# Load config and create original decoder layer
config = AutoConfig.from_pretrained("Qwen/Qwen3-30B-A3B-Instruct-2507", trust_remote_code=True)
decoder_layer = Qwen3MoeDecoderLayer(config, layer_idx=0)

# Replace MoE block with exportable version (keeps all weights)
decoder_layer = replace_moe_in_decoder_layer(decoder_layer, config)
decoder_layer.eval()

# Now it's exportable!
batch_size, seq_length = 1, 1
hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)
position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)

exported_program = export(
    decoder_layer,
    (hidden_states,),
    kwargs={"position_ids": position_ids}
)

print("✓ Export succeeded!")
```

## Method 6: Using Wrapper Class

```python
import torch
from torch.export import export
from transformers import AutoConfig
from test_pytorch.decoder_layer_exportable import Qwen3MoeDecoderLayerExportable

# Load config
config = AutoConfig.from_pretrained("Qwen/Qwen3-30B-A3B-Instruct-2507", trust_remote_code=True)

# Create exportable wrapper
decoder_layer = Qwen3MoeDecoderLayerExportable(config, layer_idx=0)
decoder_layer.eval()

# Prepare inputs
batch_size, seq_length = 1, 1
hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)
position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)

# Export
exported_program = export(
    decoder_layer,
    (hidden_states,),
    kwargs={"position_ids": position_ids}
)

print("✓ Export succeeded!")
```

## Analyzing the Exported Graph

After exporting, you can analyze the graph:

```python
# Get the graph module
gm = exported_program.graph_module

# Extract all ATen ops
aten_ops = set()
for node in gm.graph.nodes:
    if node.op == "call_function":
        aten_ops.add(str(node.target))

print(f"Total ATen ops: {len(aten_ops)}")
for op in sorted(aten_ops):
    print(f"  {op}")

# Print tabular structure
gm.graph.print_tabular()

# Save as PNG
from torch.fx.passes.graph_drawer import FxGraphDrawer
with open("decoder_layer.png", "wb") as f:
    f.write(FxGraphDrawer(gm, "decoder").get_dot_graph().create_png())
```

## Input Shapes

### Decoding Phase (token-by-token)
```python
batch_size, seq_length = 1, 1
hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)
position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)
```

### Prefill Phase (processing prompt)
```python
batch_size, seq_length = 1, 128  # 128-token prompt
hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)
position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)
```

### With Attention Mask
```python
batch_size, seq_length = 1, 1
hidden_states = torch.randn(batch_size, seq_length, config.hidden_size)
position_ids = torch.arange(0, seq_length, dtype=torch.long).unsqueeze(0)
attention_mask = torch.ones(batch_size, seq_length, dtype=torch.long)

exported_program = export(
    decoder_layer,
    (hidden_states,),
    kwargs={
        "position_ids": position_ids,
        "attention_mask": attention_mask
    }
)
```

## Recommendations

- **For quick testing**: Use Method 1 (test function)
- **For clean code**: Use Method 3 (context manager)
- **For existing models**: Use Method 5 (replace in existing layer)
- **For library integration**: Use Method 4 or 6 (helper functions/wrapper class)

## Troubleshooting

### Export fails with data-dependent error
Make sure you're using the exportable MoE block, not the original.

### Missing position_ids error
The decoder layer requires `position_ids`. Always provide them in kwargs.

### Graph too large to visualize
The full decoder layer graph can be very large. Consider:
- Exporting just the MoE block (`test_qwen3_aten_exportable`)
- Using SVG instead of PNG (scalable)
- Viewing the tabular output instead

### Different results between original and exportable
Both implementations are mathematically equivalent. Small numerical differences may occur due to floating point ordering, but they should be negligible.

## Files Reference

- `test_custom_op.py` - Main test functions
- `moe_wrapper_exportable.py` - Exportable MoE block implementation
- `decoder_layer_exportable.py` - Helper utilities for decoder layer
- `README_MoE_Export.md` - Detailed explanation of the export issue
