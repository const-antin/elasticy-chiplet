"""Prepare a fresh n=5 PnR attempt, preserving every prior run and its inputs."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('case',type=Path);ap.add_argument('--baseline-placement',type=Path,required=True)
    ap.add_argument('--schema',type=Path,required=True)
    ap.add_argument('--compiler',type=Path,required=True,
                    help='Fresh compiler binary; never inherit the old placement compiler')
    ap.add_argument('--repair-passes',default='auto',
                    help='Legal-repair budget; auto is bounded by initial overflow. Do not inherit a short diagnostic budget.')
    ap.add_argument('--ooc-config',type=Path,required=True,
                    help='Reference OOC OperatorConfigs.bsv for the same source graph')
    ap.add_argument('--ooc-parsed',type=Path,required=True,
                    help='graph_parsed.dot from the successful OOC export')
    gate=ap.add_mutually_exclusive_group(required=True)
    gate.add_argument('--prepare-ahead',type=Path,help='Delivered OOC input manifest; preparation only, never authorizes a run')
    gate.add_argument('--ooc-success',type=Path,
                    help='Audited full-layer OOC summary.json; a prefix test is insufficient')
    args=ap.parse_args();r=args.case.resolve();old=args.baseline_placement.resolve();p=r/'placement'
    lock=(r/'packing.lock').open('a')
    fcntl.flock(lock,fcntl.LOCK_EX)
    assert args.compiler.is_file() and args.ooc_config.is_file()
    sha=lambda f:hashlib.sha256(f.read_bytes()).hexdigest()
    if args.prepare_ahead:
        manifest=json.loads(args.prepare_ahead.read_text())
        oc=args.prepare_ahead.resolve().parent
        for name in ['step/llama_parallel.pb','operators/OperatorConfigs.bsv','export/graph_parsed.dot']:
            assert sha(oc/name)==manifest[name],name
        assert args.ooc_config.resolve()==oc/'operators/OperatorConfigs.bsv'
        assert args.ooc_parsed.resolve()==oc/'export/graph_parsed.dot'
        success=dict(graph_sha256=manifest['step/llama_parallel.pb'],
                     operator_configs_sha256=manifest['operators/OperatorConfigs.bsv'],
                     parsed_graph_sha256=manifest['export/graph_parsed.dot'])
    else:
        success=json.loads(args.ooc_success.read_text())
        assert success['status']=='audited' and success['all_expected_tiles_and_ends']
        assert success['weights_and_kv_read_once'] and success['pmu_spill_reload_tiles']==0
        assert success['no_fifo_overflow_underflow']
    assert args.ooc_parsed.is_file()
    assert hashlib.sha256(args.ooc_config.read_bytes()).hexdigest()==success['operator_configs_sha256']
    assert hashlib.sha256(args.ooc_parsed.read_bytes()).hexdigest()==success['parsed_graph_sha256']
    reference={k:success[k] for k in ['graph_sha256','operator_configs_sha256','parsed_graph_sha256']}
    reference['compiler_sha256']=sha(args.compiler)
    receipt=r/'packing-ahead-ready.json'
    if receipt.exists():
        prior=json.loads(receipt.read_text())
        assert prior['reference']==reference,'Prepacked inputs differ from audited OOC'
        for name,h in prior['files'].items():assert sha(r/name)==h,name
        assert json.loads((r/'ooc-stream-equivalence.json').read_text())['status']=='passed'
        assert json.loads((r/'ooc-reader-equivalence.json').read_text())['status']=='passed'
        print('Reusing verified packing; full OOC gate passed' if args.ooc_success else 'Packing already prepared')
        return
    assert not p.exists(),'Existing packing has no verified completion receipt'
    os.environ['LLAMA_SCHEMA_ROOT']=str(args.schema.resolve())
    from llama_spatial.singleton_lanes import lower
    source=r/'step'
    phases=json.loads((source/'manifest.json').read_text())['phases']
    for name in ('input_norm','residual_norm','final_residual'):
        phase=next(int(i) for i,s in phases.items() if s==name)
        dest=r/('lowered-'+name);lower(source,dest,phase=phase,allow_empty=True);source=dest
    assert hashlib.sha256((source/'llama_parallel.pb').read_bytes()).hexdigest()==success['graph_sha256'], \
        'Placed must consume the source graph that completed OOC'
    p.mkdir();shutil.copytree(source,p/'step');shutil.copy2(args.compiler,p/'pnr');shutil.copy2(old/'run.py',p/'run.py')
    opts=json.loads((old/'options.json').read_text())
    opts.update(HWSIM_PACK_REPAIR_PASSES=args.repair_passes,
        HWSIM_IO_PREFETCH_REQUIRED_READERS=str(p/'step/required-fifo-readers.json'),
        HWSIM_PACK_SNAPSHOT_OUT=str(p/'packing.json'),HWSIM_EXPORT_CHANNEL_PORTS=str(p/'channel-ports.json'))
    assert opts['HWSIM_CHIPLET_GRID_N']=='5' and opts['HWSIM_PMU_SCAN']=='1'
    (p/'options.json').write_text(json.dumps(opts,indent=2)+'\n')
    sha=lambda f:hashlib.sha256(f.read_bytes()).hexdigest()
    (r/'packing-input.json').write_text(json.dumps(dict(graph_sha256=sha(p/'step/llama_parallel.pb'),
        compiler_sha256=sha(p/'pnr'),baseline_compiler_sha256=sha(old/'pnr'),grid_n=5,link_limit=20),indent=2)+'\n')
    with (p/'controller.log').open('x') as log:
        result=subprocess.run([sys.executable,str(p/'run.py')],stdout=log,stderr=subprocess.STDOUT)
    if result.returncode == 0:
        from audit_ooc_placed_reader_contract import compare
        from audit_ooc_placed_stream_contract import compare as compare_streams
        streams=compare_streams(args.ooc_parsed,p/'graph_parsed.dot')
        (r/'ooc-stream-equivalence.json').write_text(json.dumps(streams,indent=2)+'\n')
        if streams['status'] != 'passed':
            raise RuntimeError('Placed parser stream structure differs from successful OOC')
        proof=compare(args.ooc_config,p/'graph/PackedConfigs.bsv')
        (r/'ooc-reader-equivalence.json').write_text(json.dumps(proof,indent=2)+'\n')
        if proof['status'] != 'passed':
            raise RuntimeError('Placed reader dimensions differ from the OOC reference')
        if args.prepare_ahead:
            files={str(f.relative_to(r)):sha(f) for f in p.rglob('*') if f.is_file() and f.suffix!='.log'}
            for name in ['packing-input.json','ooc-stream-equivalence.json','ooc-reader-equivalence.json']:
                files[name]=sha(r/name)
            data=dict(status='prepared_not_runtime_validated',reference=reference,files=files)
            tmp=receipt.with_suffix('.tmp');tmp.write_text(json.dumps(data,indent=2)+'\n');tmp.replace(receipt)
    raise SystemExit(result.returncode)


if __name__=='__main__':main()
