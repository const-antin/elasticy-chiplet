#!/usr/bin/env python3
"""Audit live DFlash MLP reader activation and a conservative completion bound.

Usage: python audit_live_mlp.py NAME REPLAY_ROOT READER_PLAN GRAPH_PB --cycle CC
REPLAY_ROOT contains PackedConfigs.bsv, runtime-config2.json, and run2/chip_*.log.
Pin --cycle to the aligned_cycle in an existing snapshot to reproduce that
window after a run completes. The command reads logs without changing the run.
"""
from __future__ import annotations

import argparse
from collections import Counter
import datetime
import hashlib
import json
import re
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / 'step_tl/src/proto'))
import graph_pb2


CONFIG = re.compile(r'ReconfigurableIO_3META_Config config_(\d+) = (.*?)(?=\n };)', re.S)
FILE_ID = re.compile(r'file_path_id: (\d+)')
LOCATION = re.compile(r'placement: tagged Valid Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\)')
CREDIT = re.compile(r'^\[OC_CREDIT\] cc=(\d+) rd_grants=(\d+)', re.M)
DATA_OUT = re.compile(r'^\[(\d+)\] RMU\[.*?DATA_OUT:', re.M)


def digest(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def audit(name: str, root: Path, plan_path: Path, graph_path: Path,
          original_reads: int, candidate_manifest: Path | None = None,
          sample_cycle: int | None = None) -> dict:
    plan = json.loads(plan_path.read_text())
    source_reads = sum(int(row['total_tiles']) for row in plan)
    mlp_ids = {int(row['file_path_id']) for row in plan if row['total_tiles'] == 24_320}
    assert len(mlp_ids) == 12, (name, len(mlp_ids))

    graph = graph_pb2.ProgramGraph()
    graph.ParseFromString(graph_path.read_bytes())
    phases = {phase.group_id: phase.name for phase in graph.phases}
    operators = {op.id: op for op in graph.operators}
    assert all(fid in operators and
               operators[fid].WhichOneof('op_type') == 'linear_off_chip_load'
               for fid in mlp_ids)

    runtime = json.loads((root / 'runtime-config2.json').read_text())
    assert runtime['design_mode'] == 'non-chiplet' and runtime['chiplet'] is False
    assert runtime['offchip_read_refill'] == 2
    assert runtime['offchip_refill_period'] == 1
    nodes = runtime['nodes']
    instruction_path = Path(runtime['instructions'])
    hashes = dict(graph=digest(graph_path), reader_plan=digest(plan_path),
                  packed_configs=digest(root / 'PackedConfigs.bsv'),
                  runtime_config=digest(root / 'runtime-config2.json'),
                  runtime_instructions=digest(instruction_path))
    manifest_match = None
    if candidate_manifest:
        manifest = json.loads(candidate_manifest.read_text())
        selected = next(row for row in manifest['candidates']
                        if row['candidate'] == name)
        expected = selected['artifacts']
        assert hashes['graph'] == expected['graph']['sha256']
        assert hashes['packed_configs'] == expected['config']['sha256']
        assert hashes['runtime_instructions'] == expected['instructions']['sha256']
        manifest_match = dict(path=str(candidate_manifest),
                              sha256=digest(candidate_manifest),
                              graph_config_instructions=True)
    placements = []
    for match in CONFIG.finditer((root / 'PackedConfigs.bsv').read_text()):
        body = match.group(2)
        file_id = FILE_ID.search(body)
        location = LOCATION.search(body)
        if not file_id or not location or int(file_id.group(1)) not in mlp_ids:
            continue
        x, y = map(int, location.groups())
        chips = [i for i, node in enumerate(nodes)
                 if node['x'] <= x < node['x'] + node['width']
                 and node['y'] <= y < node['y'] + node['height']]
        assert len(chips) == 1, (name, x, y, chips)
        fid = int(file_id.group(1))
        group_id = operators[fid].group_id
        phase = phases[group_id]
        assert phase in {'mlp_gate_up', 'mlp_down'}, (fid, group_id, phase)
        placements.append(dict(file_path_id=int(file_id.group(1)),
                               config_id=int(match.group(1)), location=[x, y],
                               chip=chips[0], phase_group_id=group_id,
                               phase_name=phase))
    assert len(placements) == 12, (name, len(placements))
    assert {row['file_path_id'] for row in placements} == mlp_ids

    samples: dict[int, dict[int, int]] = {}
    first_output = None
    run = root / 'run2'
    for path in sorted(run.glob('chip_*.log')):
        chip = int(path.stem.split('_')[1])
        text = path.read_text(errors='replace')
        samples[chip] = {int(cc): int(reads) for cc, reads in CREDIT.findall(text)}
        for number, line in enumerate(text.splitlines(), 1):
            match = DATA_OUT.match(line)
            if match:
                candidate = dict(cycle=int(match.group(1)) // 10,
                                 path=str(path), line=number, text=line)
                if first_output is None or candidate['cycle'] < first_output['cycle']:
                    first_output = candidate
                break
    assert len(samples) == len(nodes) == 16 and first_output is not None

    # Use the requested common cycle, or latest one available on every chip.
    # Pinning a cycle reproduces live evidence after the run has completed.
    cycle = sample_cycle if sample_cycle is not None else min(
        max(rows) for rows in samples.values())
    assert all(cycle in rows and cycle - 1024 in rows for rows in samples.values())
    per_chip = {str(chip): dict(previous=rows[cycle - 1024],
                                current=rows[cycle],
                                delta=rows[cycle] - rows[cycle - 1024])
                for chip, rows in sorted(samples.items())}
    active = {int(chip): row['delta'] for chip, row in per_chip.items() if row['delta']}
    gate = [row for row in placements if row['phase_name'] == 'mlp_gate_up']
    down = [row for row in placements if row['phase_name'] == 'mlp_down']
    assert len(gate) == 8 and len(down) == 4
    gate_chips = {row['chip'] for row in gate}
    down_chips = {row['chip'] for row in down}
    if set(active) == down_chips and set(active.values()) == {512}:
        inferred_phase = 'mlp_down'
    elif set(active) == gate_chips and set(active.values()).issubset({256, 512}):
        inferred_phase = 'mlp_gate_up'
    else:
        inferred_phase = 'unclassified'
    assert inferred_phase != 'unclassified', (name, cycle, active, gate_chips, down_chips)

    # A sustained exact per-chip credit pattern identifies the MLP reader
    # phase without inferring it from cumulative reads or elapsed time.
    expected = {'mlp_gate_up': {chip: count * 256 for chip, count in
                                Counter(row['chip'] for row in gate).items()},
                'mlp_down': {chip: count * 512 for chip, count in
                             Counter(row['chip'] for row in down).items()}}
    common_cycles = sorted(set.intersection(*(set(row) for row in samples.values())))
    matches = {name: [] for name in expected}
    for cc in common_cycles:
        if not all(cc - 1024 in row for row in samples.values()):
            continue
        change = {chip: row[cc] - row[cc - 1024] for chip, row in samples.items()
                  if row[cc] != row[cc - 1024]}
        for label, wanted in expected.items():
            if change == wanted:
                matches[label].append(cc)
    matched_windows = {}
    for label, ends in matches.items():
        runs: list[list[int]] = []
        for end in ends:
            if not runs or end != runs[-1][-1] + 1024:
                runs.append([end])
            else:
                runs[-1].append(end)
        sustained = [row for row in runs if len(row) >= 3]
        longest = max(sustained, key=len) if sustained else None
        matched_windows[label] = dict(expected_grants_by_chip=expected[label],
                                      first_sustained_window=(
                                          [sustained[0][0] - 1024, sustained[0][0]]
                                          if sustained else None),
                                      longest_sustained_run=(
                                          [longest[0] - 1024, longest[-1], len(longest)]
                                          if longest else None))

    grants = sum(row['current'] for row in per_chip.values())
    remaining = max(0, source_reads - grants)
    # Program start precedes the first observed RMU output. Every read grant
    # is provisionally counted as useful, making the remaining-work term as
    # small as possible. Shared read capacity is 2 tiles per cycle.
    completion_floor = cycle - first_output['cycle'] + remaining / 2
    original_work_target = (original_reads / 2) / 0.8
    return dict(candidate=name, captured_utc=datetime.datetime.now(
                    datetime.timezone.utc).isoformat(),
                run_dir=str(run), reader_plan=str(plan_path),
                packed_configs=str(root / 'PackedConfigs.bsv'),
                graph=str(graph_path),
                immutable_sha256=hashes,
                candidate_manifest_binding=manifest_match,
                runtime_memory_pool=dict(design_mode=runtime['design_mode'],
                                         chiplet=runtime['chiplet'],
                                         offchip_read_refill=runtime['offchip_read_refill'],
                                         offchip_write_refill=runtime['offchip_write_refill'],
                                         offchip_refill_period=runtime['offchip_refill_period']),
                aligned_cycle=cycle, credit_window=[cycle - 1024, cycle],
                per_chip_credit_snapshots=per_chip,
                total_window_read_grants=sum(row['delta'] for row in per_chip.values()),
                first_rmu_output=first_output,
                mlp_gate_up_readers=gate, mlp_down_readers=down,
                inferred_active_phase_from_chip_credits=inferred_phase,
                matched_full_rate_windows=matched_windows,
                graph_source_read_tiles=source_reads,
                cumulative_read_grants=grants,
                source_tiles_still_needed_at_least=remaining,
                original_work_source_read_tiles=original_reads,
                original_work_80_percent_cycle_target=original_work_target,
                optimistic_completion_lower_bound_cycles=completion_floor,
                excess_over_original_work_80_percent_target_cycles=(
                    completion_floor - original_work_target),
                formula='(aligned_cycle - first_RMU_output_cycle) + '
                        'max(0, graph_source_read_tiles - cumulative_read_grants) / 2',
                assumptions='The phase label is inferred from exact per-chip read-grant '
                            'patterns matching emitted reader placements; grants are not '
                            'directly attributed to individual readers. First RMU output '
                            'is an upper bound on program start; '
                            'every cumulative grant is treated as useful; '
                            'remaining reads use the full two-tile/cycle shared credit pool; '
                            'future compute, write, routing, and reconfiguration are free.')


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('name')
    parser.add_argument('replay_root', type=Path)
    parser.add_argument('reader_plan', type=Path)
    parser.add_argument('graph_pb', type=Path)
    parser.add_argument('--original-reads', type=int, default=395_650)
    parser.add_argument('--cycle', type=int, help='aligned snapshot cycle to replay')
    parser.add_argument('--candidate-manifest', type=Path,
                        default=Path(__file__).with_name('candidates.json'))
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    result = audit(args.name, args.replay_root, args.reader_plan,
                   args.graph_pb,
                   args.original_reads, args.candidate_manifest, args.cycle)
    rendered = json.dumps(result, indent=2) + '\n'
    if args.output:
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(rendered)
    else:
        print(rendered, end='')


if __name__ == '__main__':
    main()
