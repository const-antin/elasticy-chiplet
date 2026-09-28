#!/usr/bin/env python3
"""Reproduce hardware-passing performance selections; baseline selections are separate."""
from __future__ import annotations
import gzip
import importlib.util
import json
import os
from pathlib import Path
import tempfile

HERE = Path(__file__).resolve().parent

def main() -> None:
    module_spec = importlib.util.spec_from_file_location('model_reproduction', HERE.parent/'reproduce_selected_models.py')
    assert module_spec and module_spec.loader
    runner = importlib.util.module_from_spec(module_spec)
    module_spec.loader.exec_module(runner)
    selections = json.loads((HERE/'selection.json').read_text())['models']
    # Prevent an unrelated shell experiment from changing the selected search.
    for key in ('HWSIM_PLACER_TRACE_VOLUMES', 'HWSIM_PLACER_CARRY_TRAFFIC',
                'HWSIM_SEPARATE_META_CONTEXT', 'HWSIM_REPLAY_MMU_CONTEXT',
                'HWSIM_REPLAY_MMU_COUNT', 'HWSIM_PACK_CONTEXT_RESERVATIONS'):
        os.environ.pop(key, None)
    with tempfile.TemporaryDirectory(prefix='performance-model-pins-') as temp:
        runner.PINS = Path(temp)
        runner.DEFAULT_OUT = runner.ROOT/'artifacts/performance-model-reproduction'
        runner.MODELS = selections
        for model, spec in selections.items():
            target = runner.PINS/model
            target.mkdir()
            for source_key, filename, hash_key in (
                ('graph_path', spec['graph'], 'sha_graph'),
                ('config_path', 'PackedConfigs.bsv', 'sha_config'),
                ('instructions_path', 'instructions.hex', 'sha_instructions'),
            ):
                source = (HERE/spec[source_key]).resolve()
                raw = source.read_bytes()
                (target/filename).write_bytes(gzip.decompress(raw) if source.suffix == '.gz' else raw)
                runner.checked(target/filename, spec[hash_key], source_key)
            for key, value in spec.get('placement_env', {}).items():
                if isinstance(value, dict):
                    path = (HERE/value['path']).resolve()
                    runner.checked(path, value['sha256'], key)
                    spec['placement_env'][key] = str(path)
        runner.main()

if __name__ == '__main__': main()
