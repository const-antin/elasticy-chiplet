#!/usr/bin/env python3
"""Run an existing encoded layer with IO-only per-chiplet HBM after qualification."""
import argparse
import json
import os
import sys
from pathlib import Path
from contract import require_pass

p=argparse.ArgumentParser()
p.add_argument('--config', type=Path, required=True, help='existing DAM config.json')
p.add_argument('--ramulator', type=Path, required=True)
p.add_argument('--gate', type=Path, required=True)
p.add_argument('--layout', type=Path, required=True)
p.add_argument('--out', type=Path, required=True)
p.add_argument('--timeout-secs', type=float, default=86400)
p.add_argument('--model-dir', type=Path, help='optional newly built Ramulator node; checked by backend')
a=p.parse_args()
elasticy=Path(__file__).resolve().parents[2]
gate=a.gate.resolve()
report=require_pass(gate,elasticy)
hbm=gate.parent/'hbm3.json'
require_pass(gate,elasticy,hbm,report['fabric_period_fs'])
root=a.ramulator.resolve()
layout=a.layout.resolve()
if not layout.is_file():p.error('physical allocation manifest is missing')
out=a.out.resolve()
if out.exists():p.error('use a new output directory to preserve earlier measurements')
out.mkdir(parents=True)
config_path=a.config.resolve()
config=json.loads(config_path.read_text())
for key in ('instructions','data_dir'):
    if key in config:config[key]=str((config_path.parent/config[key]).resolve())
config['run_dir']=str(out)
config.pop('model',None)
config.pop('prebuilt_models',None)
config.pop('nodes',None)
config.pop('links',None)
config['cache_memory']=False
if a.model_dir:
    config.pop('design',None)
    config['chiplet']=True
    config['model']=str(a.model_dir.resolve()/'node')
os.environ.pop('DAM_PREBUILT_MODELS',None)
os.environ.update(DAM_IO_RAMULATOR='1',RAMULATOR_ROOT=str(root),
                  ELASTICY_RAMULATOR_GATE=str(gate),ELASTICY_RAMULATOR_CONFIG=str(hbm),
                  ELASTICY_IO_LAYOUT=str(layout),
                  RAMULATOR_FABRIC_PERIOD_FS=str(report['fabric_period_fs']))
selected=out/'config.json'
selected.write_text(json.dumps(config,indent=2)+'\n')
(out/'io-memory-provenance.json').write_text(json.dumps(dict(gate=report,layout=json.loads(layout.read_text()),ramulator_root=str(root)),indent=2)+'\n')
sys.path.insert(0,str(elasticy/'sim/dam'))
from backend import run_config
ok,log=run_config(selected,timeout_secs=a.timeout_secs,elasticy_root=elasticy)
print('IO_RAMULATOR_LAYER_PASS' if ok else 'IO_RAMULATOR_LAYER_FAILED',log)
sys.exit(0 if ok else 1)
