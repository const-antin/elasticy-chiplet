#!/usr/bin/env python3
"""Run every shuffle fixture on the 4x4-node DAM fabric, twice per case.

A private model substitutes file replay for the IO literal source and adds
controlled stalls/observations to the Printer sink. The PMU, its wrapper,
pipeline FIFOs, scheduling, interconnect and spill paths are production code.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import difflib
import gzip
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import threading
import time

from dataclasses import replace

from run_throughput_sweep import (ROOT, FABRIC, CHIPLETS, backend, bench, snapshot, encode, simulate,
                                  compress_logs, write_json, prepare_models)
from run_shuffle_tests import MASK_RECORD_BITS, cases, lower, shuffle, write_hex

TOTAL_CASES = len(list(cases()))


def fixture_overlay(hardware):
    patches = []
    relative = 'src/SCU/elements/ReconfigurableIOUnit.bsv'
    path = hardware / relative
    old = path.read_text()
    new, count = re.subn(r'module mkAR_Const#.*?endmodule',
                         lambda _: (ROOT / 'test/DAMShuffleSource.bsv').read_text(), old, count=1, flags=re.S)
    assert count == 1
    new = 'import RegFile::*;\n' + new
    patches.extend(difflib.unified_diff(old.splitlines(True), new.splitlines(True), relative, relative))
    path.write_text(new)
    relative = 'src/SCU/Operators/UnifiedMeta.bsv'
    path = hardware / relative
    old = path.read_text()
    new = 'import RegFile::*;\n' + old.replace(
        '    Reg#(MetaInstruction) instruction',
        '    RegFile#(Bit#(1), Bit#(256)) fixture_cfg <- mkRegFileLoad("shuffle_config.hex", 0, 0);\n'
        '    Reg#(UInt#(32)) fixture_cycle <- mkReg(0);\n'
        '    rule fixture_tick; fixture_cycle <= fixture_cycle + 1; endrule\n'
        '    Reg#(MetaInstruction) instruction', 1)
    new = new.replace('        decision <= d;',
        '        Bit#(32) gap = fixture_cfg.sub(0)[191:160];\n'
        '        if (instruction.flow == MetaTransfer && metaEnabled(instruction.outputs) == 0\n'
        '            && gap != 0 && pack(fixture_cycle) % gap == 0) d = emptyMetaDecision(state);\n'
        '        decision <= d;', 1)
    new = new.replace('                    let t <- get_time();',
        '                    let t <- get_time();\n'
        '                    if (m.body matches tagged Tag_Data {.payload, .st, .tst}\n'
        '                        &&& payload matches tagged Tag_Tile .tile)\n'
        '                        $display("[CC: %0d] SHUFFLE_OBS stage=%0d sid=%0d payload=%h st=%0d tst=%0d", t, stage_position, m.id.sid.id, tile, st, tst);', 1)
    patches.extend(difflib.unified_diff(old.splitlines(True), new.splitlines(True), relative, relative))
    path.write_text(new)
    # ABI discovery launches the private fixture model without a test case.
    # Supply its required ROMs there; actual simulations use each case's data.
    relative = 'sim/dam/build/build_node.py'
    path = hardware / relative
    old = path.read_text()
    marker = "        (Path(temporary)/'instructions.hex').write_text('00000000\\n')"
    assert old.count(marker) == 1
    new = old.replace(marker, marker + "\n" +
        "        for name, count in (('shuffle_input.hex', 65536), "
        "('shuffle_masks.hex', 65536), ('shuffle_config.hex', 1)):\n"
        "            (Path(temporary)/name).write_text('0\\n' * count)", 1)
    patches.extend(difflib.unified_diff(old.splitlines(True), new.splitlines(True), relative, relative))
    path.write_text(new)
    return ''.join(patches)


def physical_rank(rank, rows, cols):
    """Rank after downtiling.

    The downtiler visits every Shuffle (downtiler.rs visit_shuffle) but raises
    rank by the number of tile dimensions it actually adds. A 2-D tensor tile
    gains two; a scalar select channel gains none, so its physical rank equals
    its logical rank.
    """
    return rank if (rows, cols) == (0, 0) else rank + 2


# The index stream carries its own stop levels, packed into the same record as
# the mask exactly as run_shuffle_tests.py does: mask in [511:0], st in
# [515:512], t_st in [519:516]. Keeping them in one record (rather than a
# parallel file) means the fixture cannot emit more masks than stop levels.
INDEX_RECORD_BITS = 520


def index_records(tiles, masks, rank):
    """One record per item: its global mask plus st = tile.st - (rank - 1).

    shuffle_spec.txt: an item ends when the data stop token reaches rank-1, and
    the matching index entry carries the level above it, so the final item of a
    group carries the outer stop rather than zero.
    """
    records, mask_index = [], 0
    for tile in tiles:
        if tile.st >= rank - 1:
            stop = tile.st - (rank - 1)
            records.append((stop << 516) | (stop << 512) | masks[mask_index])
            mask_index += 1
    return records


def fabric_for(args):
    """The sweep's fabric at the fixture's 4-bit payload width."""
    fabric = CHIPLETS if args.chiplet else replace(FABRIC, scalar_bits=4)
    return replace(fabric, transport_mode=args.transport_mode) if args.transport_mode else fabric


def program(ni, nm, rank, phys, offset, fabric):
    original = (ROOT / bench.PROGRAM).read_text()
    prefix = original[:original.index('typedef 8 NUM_TILES_PER_GROUP;')]
    definitions, instructions = [], []
    for round_id in range(2):
        for role, count in enumerate((ni, nm)):
            sid = 2 * round_id + role
            name = f'io_{sid}'
            source = fabric.io if role == 0 else fabric.mask_io
            definitions.append(f'''ReconfigurableIO_3META_Config {name} = ReconfigurableIO_3META_Config {{
 io1: tagged Valid tagged Tag_AR_Const AR_ConstCfg {{output_idx: 0, value: {role}, count: {count}}},
 mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
 id: StreamID {{id: {sid}, compute_type: ComputeType_IO}},
 targets: vecFromListPad(Cons(tagged Valid TargetLoc {{gpid: GlobalPortID {{sid: StreamID {{id: {round_id}, compute_type: ComputeType_PMU}}, pid: {role}}}, location: Location {{x: {fabric.pmu[0]}, y: {fabric.pmu[1]}}}}}, Nil), tagged Invalid),
 ready: True, placement: tagged Valid Location {{x: {source[0]}, y: {source[1]}}}, order_index: {round_id}
}};''')
            instructions.append(f'encoder.writeInstruction(tagged Tag_IO_3META {name});')
        name = f'pmu_{round_id}'
        definitions.append(f'''ReconfigurablePMU_3META_COMPUTE_Config {name} = ReconfigurablePMU_3META_COMPUTE_Config {{
 pmu1: tagged Valid tagged Tag_Shuffle ShuffleConfig {{data_input_idx: 0, index_input_idx: 1, data_output_idx: 0, index_output_idx: 1, num_buckets: 128, rank: {phys}, logical_rank: {rank}, index_offset: {offset}, evict_priority: tagged Valid 1}},
 mu1: tagged Valid tagged Tag_Printer PrinterConfig {{input_idx: 0}}, mu2: tagged Valid tagged Tag_Printer PrinterConfig {{input_idx: 1}}, mu3: tagged Invalid, cu1: tagged Invalid,
 id: StreamID {{id: {round_id}, compute_type: ComputeType_PMU}}, targets: replicate(tagged Invalid),
 ready: False, placement: tagged Valid Location {{x: {fabric.pmu[0]}, y: {fabric.pmu[1]}}}, order_index: {round_id}
}};''')
        instructions.append(f'encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE {name});')
    return prefix + '\n'.join(definitions) + '''
(* synthesize *) module mkPackedConfigsSmoke(Empty);
 InstructionEncoder#(AnyGroupConfig) encoder <- mkInstructionEncoder;
 mkAutoFSM(seq
''' + '\n'.join(instructions) + '''
 encoder.close();
 $finish(0);
 endseq);
endmodule
endpackage
'''


# The fixture wires two Printers: one sinks the shuffled data, one sinks the
# bucket selector the PMU now emits on token_out. Each closes once per round.
PRINTERS = 2

# UnifiedMeta stage_position of the Printer sinking shuffled data (mu1).
# mu2, stage 2, sinks the bucket selector.
DATA_STAGE = '1'


def validate(log, expected, inputs):
    if re.search(r'\b(?:FAIL|FATAL|ERROR):?\s', log):
        raise ValueError('Simulator reported a failure')
    tagged = re.findall(r'\[CC:\s*(\d+)\] SHUFFLE_OBS stage=(\d+) sid=(\d+) payload=([0-9a-fA-F]+) st=(\d+) tst=(\d+)', log)
    # Shuffle emits shuffled data on data_out and a bucket selector on
    # token_out; the fixture sinks them in mu1 and mu2 respectively, and
    # UnifiedMeta's stage_position identifies which. Selecting by stage rather
    # than by count matters: for small fixtures both streams can be the same
    # length (e.g. bucket_0 sees 2 of each).
    by_stage = {}
    for cc, stage, sid, payload, st, tst in tagged:
        by_stage.setdefault(stage, []).append((cc, sid, payload, st, tst))
    observed = by_stage.get(DATA_STAGE, [])
    if len(observed) != 2 * len(expected):
        counts = {k: len(v) for k, v in by_stage.items()}
        raise ValueError(f'Output count mismatch across the two rounds: stage counts {counts}, '
                         f'data stage {DATA_STAGE} had {len(observed)}, expected {2 * len(expected)}')
    if log.count('Printer received end token') != 2 * PRINTERS:
        raise ValueError('Expected two completed configuration/run cycles')
    if not expected:
        # empty_streams: both rounds configure and close with no payloads.
        return dict(status='passed', rounds=2, windows=[], inputs=0, outputs=0,
                    input_flits_per_cycle=None, copies_per_store_cycle=None,
                    output_flits_per_cycle=None)
    windows = []
    for sid in (0, 1):
        rows = [(int(c), int(p, 16) | (int(st) << 128) | (int(tst) << 132))
                for c, s, p, st, tst in observed if int(s) == sid]
        if [v for _, v in rows] != expected:
            raise ValueError(f'Round {sid}: payload/order/physical stop/logical stop mismatch ({len(rows)} outputs)')
        saves = []
        for line in log.splitlines():
            if bench.SAVE.search(line) and bench.DATA.search(line) and re.search(r'sid:\s*StreamID\s*\{\s*id:\s*' + str(sid) + r'\b', line):
                saves.append(int(bench.CYCLE.search(line)[1]))
        if len(saves) != inputs:
            raise ValueError(f'Round {sid}: expected {inputs} input tiles, got {len(saves)}')
        windows.append(dict(round=sid, input_first=saves[0], input_last=saves[-1],
                            output_first=rows[0][0], output_last=rows[-1][0]))
    first, last = windows[0], windows[-1]
    def rate(count, begin, end):
        return count / (end - begin) if end > begin else None
    return dict(status='passed', rounds=2, windows=windows,
                inputs=2 * inputs, outputs=2 * len(expected),
                input_flits_per_cycle=rate(2 * inputs, first['input_first'], last['input_last']),
                copies_per_store_cycle=rate(2 * len(expected), first['input_first'], last['input_last']),
                output_flits_per_cycle=rate(2 * len(expected), first['output_first'], last['output_last']),
                first_round_copies_per_store_cycle=rate(len(expected), first['input_first'], first['input_last']),
                first_round_output_flits_per_cycle=rate(len(expected), first['output_first'], first['output_last']))


def revalidate(out, fabric):
    """Recheck saved fabric captures without repeating hardware simulations."""
    bench.SAVE = fabric.save_pattern()
    results, failures = [], []
    for name, tiles, masks, rank, rows, cols, in_gap, out_gap, offset in cases():
        point = out / name
        try:
            report = json.loads((point / 'sim/report.json').read_text())
            if report['grid'] != [4, 4] or report['grid_n'] != 1 or len(report['nodes']) != 16:
                raise ValueError('Unexpected simulation topology')
            path = point / fabric.log
            log = path.read_text() if path.exists() else gzip.open(str(path) + '.gz', 'rt').read()
            expected = lower(shuffle(tiles, masks, rank, offset), rows, cols)
            actual = validate(log, expected, len(lower(tiles, rows, cols)))
            results.append(dict(case=name, **actual, execution_cycles=report['execution_cycles']))
            compress_logs(point)
        except Exception as exc:
            failures.append(dict(case=name, error=str(exc)))
    previous = json.loads((out / 'status.json').read_text())
    write_json(out / 'revalidation.json', dict(previous_status=previous,
        validator_sha256=backend.digest(Path(__file__)),
        note='Rechecked saved full-fabric captures with explicit StreamID matching; pid is not a stream ID.',
        passed=len(results), failures=failures))
    write_json(out / 'results.json', sorted(results, key=lambda r: r['case']))
    write_json(out / 'status.json', dict(state='complete' if len(results) == TOTAL_CASES else 'failed',
        total=TOTAL_CASES, completed=len(results), failures=failures, **fabric.topology))
    print(f'Revalidated {len(results)}/{TOTAL_CASES} shuffle cases; {len(failures)} failures', flush=True)
    return int(bool(failures))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--work', type=Path)
    parser.add_argument('--jobs', type=int, default=3)
    parser.add_argument('--case', action='append')
    parser.add_argument('--reuse-work', action='store_true', help='Reuse an already built private fixture snapshot')
    parser.add_argument('--revalidate-only', action='store_true', help='Recheck saved captures without running simulations')
    parser.add_argument('--chiplet', action='store_true',
                        help='Historical layout: 16 separate one-cell chips, legacy VC')
    parser.add_argument('--transport-mode', choices=('legacy', 'hybrid'),
                        help="Override the fabric's VC transport")
    args = parser.parse_args()
    fabric = fabric_for(args)
    if args.revalidate_only:
        return revalidate(args.output.resolve(), fabric)
    if args.work is None:
        parser.error('--work is required when running simulations')
    if not 1 <= args.jobs <= 3:
        parser.error('jobs must be 1..3')
    available = list(cases())
    if args.case and set(args.case) - {c[0] for c in available}:
        parser.error('unknown shuffle case')
    # A design fabric's node build reads designs/ beside its elasticy root, so
    # the private snapshot is work/elasticy with work/designs beside it.
    out, work = args.output.resolve(), args.work.resolve()
    hardware = work / 'elasticy'
    out.mkdir(parents=True, exist_ok=False)
    if args.reuse_work:
        # Reconstruct the intended overlay independently, then compare every
        # hardware source with the existing snapshot before trusting its cache.
        import tempfile
        import shutil
        with tempfile.TemporaryDirectory() as directory:
            check = Path(directory)
            for name in ('src/SCU/elements/ReconfigurableIOUnit.bsv', 'src/SCU/Operators/UnifiedMeta.bsv',
                         'sim/dam/build/build_node.py'):
                (check / name).parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(ROOT / name, check / name)
            patch = fixture_overlay(check)
            for path in backend.source_files(ROOT):
                relative = path.relative_to(ROOT)
                expected = check / relative if (check / relative).exists() else path
                if backend.digest(hardware / relative) != backend.digest(expected):
                    raise ValueError(f'Private snapshot source differs: {relative}')
        (out / 'fixture.patch').write_text(patch)
        for name in ('run_dam_shuffle.py', 'run_throughput_sweep.py', 'run_shuffle_tests.py', 'DAMShuffleSource.bsv'):
            shutil.copy2(ROOT / 'test' / name, hardware / 'test' / name)
    else:
        snapshot(hardware)
        (work / 'designs').symlink_to(ROOT.parent / 'designs', target_is_directory=True)
        (out / 'fixture.patch').write_text(fixture_overlay(hardware))
    os.environ['DAM_BUILD_JOBS'] = '8'
    # A design run resolves the driver through the private snapshot too.
    for name in ('runtime', 'setup_dam.py', 'deps'):
        link = hardware / 'sim/dam' / name
        if (ROOT / 'sim/dam' / name).exists() and not link.exists():
            link.symlink_to(ROOT / 'sim/dam' / name)
    models = prepare_models(hardware, fabric)
    driver = backend.ensure_driver(ROOT)
    bench.SAVE = fabric.save_pattern()
    write_json(out / 'provenance.json', dict(**fabric.topology,
        model_sha256={key: backend.digest(model / 'node.so') for key, model in models.items()},
        revision=subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
        fixture_locations=dict(data_source=list(fabric.io), mask_source=list(fabric.mask_io),
                               pmu=list(fabric.pmu)),
        driver_sha256=backend.digest(driver), model={key: str(model) for key, model in models.items()},
        source_sha256={str(p.relative_to(hardware)): backend.digest(p) for p in backend.source_files(hardware)},
        harness_sha256={name: backend.digest(hardware / 'test' / name) for name in
                        ('run_dam_shuffle.py', 'run_throughput_sweep.py', 'run_shuffle_tests.py',
                         'DAMShuffleSource.bsv', 'golden_model/pmu_shuffle_model.py')},
        fixture_patch_sha256=backend.digest(out / 'fixture.patch'), command=sys.argv))
    selected = [c for c in available if not args.case or c[0] in args.case]
    if not selected:
        parser.error('no matching cases')
    status = dict(state='running', total=len(selected), completed=0, failures=[], **fabric.topology)
    results, lock, cancel = [], threading.Lock(), threading.Event()
    def run(name, point, expected, ni):
        try:
            report = simulate(driver, models, point, 1800, cancel, fabric, root=hardware)
            log = (point / fabric.log).read_text()
            result = dict(case=name, **validate(log, expected, ni), execution_cycles=report['execution_cycles'])
            compress_logs(point)
            with lock:
                results.append(result)
                write_json(out / 'results.json', sorted(results, key=lambda r: r['case']))
                status['completed'] += 1
                print('PASS', name, result['copies_per_store_cycle'], result['output_flits_per_cycle'], flush=True)
        except Exception as exc:
            with lock:
                status['failures'].append(dict(case=name, error=str(exc)))
                print('FAIL', name, str(exc), flush=True)
        finally:
            with lock:
                write_json(out / 'status.json', status)
    write_json(out / 'status.json', status)
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        pending = []
        for name, tiles, masks, rank, rows, cols, in_gap, out_gap, offset in selected:
            point = out / name
            point.mkdir()
            inputs, expected = lower(tiles, rows, cols), lower(shuffle(tiles, masks, rank, offset), rows, cols)
            phys = physical_rank(rank, rows, cols)
            records = index_records(tiles, masks, rank)
            if len(records) != len(masks):
                raise ValueError(f'{name}: {len(records)} item closes but {len(masks)} masks')
            write_hex(point / 'shuffle_input.hex', inputs, 34)
            write_hex(point / 'shuffle_masks.hex', records, INDEX_RECORD_BITS // 4)
            write_hex(point / 'shuffle_expected.hex', expected, 34)
            config = [len(inputs), len(masks), len(expected), rank, in_gap, out_gap, 0, offset]
            write_hex(point / 'shuffle_config.hex', [sum(v << (32*i) for i, v in enumerate(config))], 64)
            encode(hardware, program(len(inputs), len(masks), rank, phys, offset, fabric), point, fabric)
            pending.append(pool.submit(run, name, point, expected, len(inputs)))
        for future in as_completed(pending):
            future.result()
    status['state'] = 'complete' if status['completed'] == len(selected) else 'failed'
    write_json(out / 'status.json', status)
    return int(status['state'] != 'complete')


if __name__ == '__main__':
    raise SystemExit(main())
