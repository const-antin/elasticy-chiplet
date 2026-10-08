#!/usr/bin/env python3
"""Prepare an isolated freeze adaptation for qualification before landing."""
import argparse
import json
from pathlib import Path
import shutil


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--freeze', type=Path, required=True)
    parser.add_argument('--main', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    source, current, destination = args.freeze, args.main, args.output
    destination.mkdir(exist_ok=False)
    target = destination/'elasticy'
    target.mkdir()
    for name in ('src', 'test/rtl', 'test/Misc', 'res'):
        shutil.copytree(source/'elasticy'/name, target/name)
    shutil.copy2(source/'elasticy/Makefile', target/'Makefile')
    (target/'bsc-contrib').symlink_to(source/'elasticy/bsc-contrib', target_is_directory=True)

    path = target/'src/SMU/BSV_PMU.bsv'
    text = path.read_text()
    old = 'accum_remote_work <- mkSizedFIFOF(valueOf(AccumOwnerCapacity));'
    assert text.count(old) == 1
    text = text.replace(old, 'accum_remote_work <- mkPipelineFIFOF;')
    lines = []
    for line in text.splitlines(keepends=True):
        lines.append(line)
        fifo = ('fifo_in_upd' in line or 'fifo_out_upd' in line) and 'replicateM(mkSizedFIFOF' in line
        interface = line.strip().startswith('interface ') and ('out_upd' in line or 'in_upd' in line)
        if fifo or interface:
            lines.append(line.replace('out_upd', 'out_accum_ack').replace('in_upd', 'in_accum_ack')
                         .replace('PMUUpdBits', 'PMUAccumCompletionBits'))
    text = ''.join(lines)
    implementation = (current/'src/SMU/BSV_PMU.bsv').read_text()
    begin = implementation.index('    // Completions have a narrow, independent network.')
    end = implementation.index('    // Match by address;', begin)
    block = implementation[begin:end]
    begin = text.index('    (* preempts = "accum_send_ack, phase7_store" *)')
    end = text.index('    // Match by address;', begin)
    text = text[:begin] + block + text[end:]
    text = text.replace('    (* preempts = "accum_send_ack, send_neighbor_reply" *)\n', '')
    text = text.replace('|| fifo_out_rsp_space[d].notEmpty || fifo_out_dealloc[d].notEmpty',
                        '|| fifo_out_rsp_space[d].notEmpty || fifo_out_dealloc[d].notEmpty\n'
                        '                || fifo_out_accum_ack[d].notEmpty')
    path.write_text(text)

    wrappers = ('src/SMU/SynthBSV_PMU.bsv', 'src/SCU/elements/ReconfigurableMemoryUnit.bsv',
                'src/SCU/Groups/PMUSpillPort.bsv', 'src/SCU/Groups/Reconfigurable_PMU_3META_COMPUTE.bsv',
                'src/SCU/Groups/Reconfigurable_MATMUL_2BUF_1BUF.bsv')
    for name in wrappers:
        path = target/name
        lines = []
        for line in path.read_text().splitlines(keepends=True):
            lines.append(line)
            if line.strip().startswith('interface ') and ('out_upd' in line or 'in_upd' in line):
                lines.append(line.replace('out_upd', 'out_accum_ack').replace('in_upd', 'in_accum_ack')
                             .replace('PMUUpdBits', 'PMUAccumCompletionBits'))
        path.write_text(''.join(lines))
    path = target/'src/Interconnect/NeighborInterconnect.bsv'
    text = path.read_text().replace('    interface SpillLane#(PMUReqDataBits)  req_data;',
                                   '    interface SpillLane#(PMUReqDataBits)  req_data;\n'
                                   '    interface SpillLane#(PMUAccumCompletionBits) accum_ack;')
    path.write_text(text)
    path = target/'src/System/ModernHeteroSystem.bsv'
    lines = []
    for line in path.read_text().splitlines(keepends=True):
        lines.append(line)
        if 'bfs_out_upd' in line and 'mkConnection' in line:
            lines.append(line.replace('out_upd', 'out_accum_ack').replace('in_upd', 'in_accum_ack'))
        elif 'upd_lane' in line:
            lines.append(line.replace('upd_lane', 'accum_ack_lane').replace('PMUUpdBits', 'PMUAccumCompletionBits')
                         .replace('in_upd', 'in_accum_ack').replace('out_upd', 'out_accum_ack')
                         .replace('interface upd =', 'interface accum_ack =').replace(' update"', ' accumulation ack"'))
    path.write_text(''.join(lines))

    for name in ('sim/dam/node/DamNodeProtocol.bsv', 'sim/dam/node/NodeWorker.bsv',
                 'sim/dam/node/native/node_bridge.cpp'):
        path = target/name
        path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(current/name, path)
    tests = ('PMUAccumContentionTest.bsv', 'PMUAccumPipelineTimingTest.bsv', 'PMUAccumWindowFullTest.bsv',
             'PMUAccumWindowTimingTest.bsv', 'PMUAccumWindowHarness.bsv', 'PMUAccumReciprocalTest.bsv',
             'PMUAccumRemoteTest.bsv', 'PMUAccumMixedTrafficTest.bsv', 'run_pmu_accum_pipeline.py',
             'run_pmu_virtual_accum.py')
    for name in tests:
        shutil.copy2(current/'test'/name, target/'test'/name)
    (destination/'origin.json').write_text(json.dumps(dict(freeze_source=str(source), main_source=str(current),
        status='scratch adaptation for qualification, not landed'), indent=2)+'\n')
    print(destination)


if __name__ == '__main__':
    main()
