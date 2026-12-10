import json
import os
from pathlib import Path
import subprocess
import sys


def test_selected_compiler_and_symbol_binding(tmp_path):
    compiler = tmp_path / 'fake compiler'
    output = tmp_path / 'args.json'
    compiler.write_text('#!/usr/bin/env python3\nimport json,os,sys\nopen(os.environ["ARGS_OUTPUT"],"w").write(json.dumps(sys.argv[1:]))\n')
    compiler.chmod(0o755)
    wrapper = Path(__file__).resolve().parents[1] / 'build/cxx_wrapper.py'
    for mode in ('ordinary', 'symbolic'):
        subprocess.run([sys.executable, str(wrapper), '-shared', '-Wl,-Bsymbolic', 'path with spaces.o'],
                       env=dict(os.environ, DAM_CXX=str(compiler), DAM_LINK_MODE=mode, ARGS_OUTPUT=str(output)), check=True)
        args = json.loads(output.read_text())
        assert ('-Wl,-Bsymbolic' in args) == (mode == 'symbolic')
        assert args[-1] == 'path with spaces.o'
