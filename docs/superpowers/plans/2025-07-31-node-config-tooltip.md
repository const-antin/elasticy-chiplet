# Enhanced Node Config Hover Display — Implementation Plan

> **For agentic workers:** Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Display the complete node configuration from the graph JSON in hover tooltips, formatted as a structured key:value list.

**Architecture:** Serialize the full node object from `node_map` into `nodes_json` in the Python backend, then extend the JavaScript tooltip handler to iterate through all node properties and format them readably, appending to the existing trace/status info.

**Tech Stack:** Python (data serialization), JavaScript (DOM/tooltip rendering), HTML (display)

## Global Constraints

- Python 3.7+
- No new dependencies — use only stdlib
- Maintain backward compatibility with existing tooltip display
- Handle nested structures (lists, dicts) with light indentation

---

### Task 1: Serialize Full Node Config into nodes_json

**Files:**
- Modify: `/Users/konstantinhossfeld/git/kunle/elasticy-integrated/hwsim/tools/visualize_df_sim.py:560-578`

**Interfaces:**
- Consumes: `node_map` dict (already available), `node` dict from `node_map.items()`
- Produces: Updated `nodes_json` list where each node includes a `full_config` field containing the complete node dict

**Steps:**

- [ ] **Step 1: Locate the nodes_json construction in generate_html()**

Around line 560, the function builds `nodes_json` by iterating over `node_map.items()`. Currently it extracts only specific fields. We need to add the full node object.

- [ ] **Step 2: Add full_config field to each node entry**

After line 577 (the closing brace of each node dict in `nodes_json.append()`), add a new field:

```python
{
    "id": nid,
    "sid": n.get("graph_node_id"),
    "operator": op,
    # ... existing fields ...
    "errors": ns.get("errors", []),
    "full_config": n,  # Add this line: serialize complete node dict
}
```

- [ ] **Step 3: Verify the change**

Read the modified section to confirm `full_config` is added to every node entry and the dict syntax is valid.

- [ ] **Step 4: Commit**

```bash
git add hwsim/tools/visualize_df_sim.py
git commit -m "feat: serialize full node config for tooltip display"
```

---

### Task 2: Update JavaScript Tooltip to Display All Node Config Fields

**Files:**
- Modify: `/Users/konstantinhossfeld/git/kunle/elasticy-integrated/hwsim/tools/visualize_df_sim.py:1228-1263` (the HTML_TEMPLATE's mouseenter handler)

**Interfaces:**
- Consumes: `n.full_config` (dict from Task 1), existing `n.operator`, `n.status`, `n.total`, `n.pid_lines`, `n.channel_summaries`, `n.targets`, `n.errors`
- Produces: Extended tooltip text that includes all node config fields after existing trace info

**Steps:**

- [ ] **Step 1: Create a helper function to format node config**

Add this function inside the `<script>` block (before the `allNodes.forEach` loop around line 1228):

```javascript
function formatNodeConfig(configObj, indent = '') {
  let lines = [];
  for (const [key, value] of Object.entries(configObj)) {
    if (value === null || value === undefined) {
      lines.push(`${indent}${key}: (null)`);
    } else if (Array.isArray(value)) {
      lines.push(`${indent}${key}: [${value.join(', ')}]`);
    } else if (typeof value === 'object') {
      lines.push(`${indent}${key}: {`);
      lines.push(formatNodeConfig(value, indent + '  '));
      lines.push(`${indent}}`);
    } else {
      lines.push(`${indent}${key}: ${value}`);
    }
  }
  return lines.join('\n');
}
```

- [ ] **Step 2: Locate the tooltip content builder in mouseenter handler**

Find the section around line 1233-1254 where `html` is built for the tooltip. This is where we add the full config.

- [ ] **Step 3: Add full config section to tooltip**

After the existing error section (after line 1259, before the closing brace), add:

```javascript
    if (n.full_config) {
      html += '\n\n─── Full Node Config ───';
      html += '\n' + formatNodeConfig(n.full_config);
    }
```

- [ ] **Step 4: Test the change by visual inspection**

Read the modified mouseenter block to verify the logic flows correctly and the config will be appended to existing content.

- [ ] **Step 5: Commit**

```bash
git add hwsim/tools/visualize_df_sim.py
git commit -m "feat: display full node config in hover tooltip"
```

---

### Task 3: Manual Test — Run visualize_df_sim and Verify Hover Display

**Files:**
- Test: Run existing `visualize_df_sim.py` on the example data provided in your initial command

**Interfaces:**
- Consumes: Graph JSON and trace JSONL files from user's working directory
- Produces: HTML visualization with enhanced hover tooltips

**Steps:**

- [ ] **Step 1: Run visualize_df_sim with existing example data**

```bash
cd /Users/konstantinhossfeld/git/kunle/elasticy-integrated
python3 hwsim/tools/visualize_df_sim.py \
  --graph example/out/dynamic_combined_elasticy/hwsim/dfsim_graph.json \
  --trace example/out/dynamic_combined_elasticy/hwsim/dfsim_trace.jsonl \
  -o example/out/dynamic_combined_elasticy/hwsim/dfsim_viz.html
```

Expected: Script runs without error and writes HTML file.

- [ ] **Step 2: Open the generated HTML in a browser**

Navigate to the output HTML file and open it in Chrome or Firefox.

- [ ] **Step 3: Hover over a node on the graph and verify full config displays**

Hover over any node (e.g., the first one) and check that:
- The tooltip appears
- It shows the existing status/trace info at the top
- Below that, it shows "─── Full Node Config ───"
- All fields from the node's JSON config are displayed in `key: value` format
- Nested structures (lists, dicts) are indented and readable

- [ ] **Step 4: Test with multiple nodes**

Hover over 2-3 different nodes to ensure the format is consistent.

- [ ] **Step 5: Commit test observations**

```bash
git add -A
git commit -m "test: verify full node config display in hover tooltips"
```

---
