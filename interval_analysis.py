# This here parses the output from a simulation run, and generates an interval graph for each operation.

import re
from collections import defaultdict
from collections import Counter
import matplotlib.pyplot as plt

### Obtaining Data ###

filename = "tmp.out"

# Process the file line by line to save memory
active_cycles = defaultdict(list)
module_names = {}

with open(filename, "r") as f:
    for line in f:
        match = re.search(r"\[Cycle\s+(\d+),\s*(?:ID|id)\s*:?\s*(\d+)\]", line, re.IGNORECASE)
        if match:
            # Try to extract module name if present
            module_match = re.search(r"Module\s+(mk\w+)", line)
            cycle = int(match.group(1))
            id = int(match.group(2))
            # Save module name for the ID if not already saved
            if module_match:
                module_name = module_match.group(1)
                if id not in module_names:
                    module_names[id] = module_name
            elif id in module_names and module_match:
                module_name = module_match.group(1)
                if module_names[id] != module_name:
                    raise ValueError(f"Inconsistent module name for ID {id}: {module_names[id]} vs {module_name}")

            active_cycles[id].append(cycle)

### Resource Utilization ###
# Count total cycles (assuming all nodes could be active in all cycles)
max_cycle = max([max(cycles) for cycles in active_cycles.values()]) if active_cycles else 0

# Find the maximum cycle number
total_cycles = max_cycle + 1

# Map module names to node IDs
type_to_ids = defaultdict(list)
for nid, mname in module_names.items():
    type_to_ids[mname].append(nid)

# Count active cycles per node
active_cycles_count = {nid: len(cycles) for nid, cycles in active_cycles.items()}

print("Resource Utilization per Node Type:")
for mname, ids in type_to_ids.items():
    total_active = sum(active_cycles_count.get(nid, 0) for nid in ids)
    node_count = len(ids)
    utilization = total_active / (node_count * total_cycles) if node_count > 0 else 0
    print(f"{mname}: {utilization:.4f} ({total_active} active cycles, {node_count} nodes, {total_cycles} total cycles)")


### Visualization ###

# Get all unique compute node IDs and sort them
node_ids = sorted(active_cycles.keys())

# Create a 2D array for activity: rows=node_ids, columns=cycles
activity = []
for node_id in node_ids:
    row = [0] * (max_cycle + 1)
    for cycle in active_cycles[node_id]:
        row[cycle] = 1
    activity.append(row)

plt.figure(figsize=(12, len(node_ids) * 0.5 + 2))
for idx, node_id in enumerate(node_ids):
    cycles = [i for i, val in enumerate(activity[idx]) if val]
    plt.scatter(cycles, [idx]*len(cycles), marker='o', s=20, label=f'Node {node_id}')

# Prepare y-axis labels with both ID and module name (if available)
yticklabels = []
for nid in node_ids:
    if nid in module_names:
        yticklabels.append(f'ID {nid} ({module_names[nid]})')
    else:
        yticklabels.append(f'ID {nid}')

plt.yticks(range(len(node_ids)), yticklabels)
plt.xticks(range(0, max_cycle+1, max(1, (max_cycle+1)//20)))
plt.xlabel('Cycle')
plt.ylabel('Compute Node')
plt.title('Active Cycles per Compute Node')
plt.tight_layout()
plt.show()