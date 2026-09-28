"""Combine resource and endpoint floors without counting network contention twice.

This is an optimistic lower bound, not a predicted no-congestion runtime.
The phase sum requires serial phase execution. Local non-GEMM work, pipeline
latency, token dependencies, scheduling and reconfiguration can raise it.
"""
import json
from pathlib import Path

root = Path(__file__).resolve().parent
endpoint = json.loads((root / 'packing/endpoint-floors.json').read_text())
roof = json.loads((root.parent / 'reports/final-hardware-roofline.json').read_text())
result = {'assumptions': __doc__, 'models': {}}
for model in ('mamba', 'dflash'):
    local = json.loads((root / f'{model}-local-compute.json').read_text())
    local_phases = local['phases']
    rows = []
    for phase in endpoint[model]['phases']:
        name = phase['phase']
        matches = [v['local_compute_floor'] for k, v in local_phases.items()
                   if k == f'graph_phase_{name}_placement.json']
        assert len(matches) <= 1, (name, matches)
        compute = matches[0] if matches else 0
        floor = max(phase['ideal_routes_floor'], compute)
        rows.append(dict(phase=name,
                         aggregate_resource_floor=phase['resource_floor'],
                         single_channel_floor=phase['single_channel_floor'],
                         destination_port_floor=phase['input_port_floor'],
                         local_gemm_floor=compute,
                         ideal_transport_lower_bound=floor))
    cycles = roof[model]['hardware_execution_cycles']
    aggregate = roof[model]['production']['aggregate_ideal_cycles']
    lower = sum(row['ideal_transport_lower_bound'] for row in rows)
    result['models'][model] = dict(
        baseline_cycles=cycles,
        aggregate_roof_cycles=aggregate,
        target_cycles_for_80_percent=aggregate / .8,
        serial_phase_ideal_transport_lower_bound=lower,
        conditional_roof_fraction_upper_bound=aggregate / lower,
        maximum_cycles_removable_under_this_bound=cycles - lower,
        phases=rows)
output = root / 'counterfactual-bounds.json'
output.write_text(json.dumps(result, indent=2) + '\n')
print(output)
for model, row in result['models'].items():
    print(model, row['serial_phase_ideal_transport_lower_bound'],
          row['conditional_roof_fraction_upper_bound'])
