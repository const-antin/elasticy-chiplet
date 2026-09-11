"""Execute writer trace checks against BSV and the production analysis parser."""
from pathlib import Path
import importlib.util
import os
import subprocess
import sys
import tempfile
root = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('cross_sim', root/'scripts/analyze_cross_sim_io.py')
analysis = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = analysis
spec.loader.exec_module(analysis)
hardware = root/'elasticy'
with tempfile.TemporaryDirectory(prefix='address-write-trace-') as directory:
    out = Path(directory)
    paths = sorted({str(p.parent) for p in (hardware/'src').rglob('*.bsv')})
    common = ['bsc','-sim','-cpp','-aggressive-conditions','-bdir',directory,'-simdir',directory,'-info-dir',directory,'-p',':'.join(['+',*paths])]
    source = root/'tests/fixtures/address_write_trace/AddressWriteTraceProbe.bsv'
    for flags in (['-u','-g','mkAddressWriteTraceProbe',str(source)], ['-e','mkAddressWriteTraceProbe','-Xc++','-O0','-o',str(out/'probe')]):
        result = subprocess.run(common+flags, env=dict(os.environ,LC_ALL='C'),capture_output=True,text=True)
        if result.returncode: raise SystemExit(result.stdout+result.stderr)
    result = subprocess.run([str(out/'probe')],capture_output=True,text=True)
    print(result.stdout)
    assert result.returncode == 0 and 'PASS write trace' in result.stdout and 'FAIL' not in result.stdout
    log = out/'writer.log'; log.write_text(result.stdout)
    sinks = {}; status = analysis.load_elasticy_log(log,sinks)
    assert status.trace_events == 6, f'expected 4 data and 2 End events, got {status.trace_events}'
    for file_id in (160,161):
        sink = sinks[file_id]
        assert [(e.kind,e.st,e.end) for e in sink.elasticy_events] == [('Tile',0,False),('Tile',1,False),('End',0,True)]
        assert [d for d in sink.tensor_shape_tiled if d] == [2]
        assert analysis.check_elasticy_completeness(sink,status).passed
    assert result.stdout.index('CONTROL_EOF_RELEASE') < result.stdout.index('[AW_END',result.stdout.index('CONTROL_EOF_RELEASE'))
    print('PASS production analysis parses exact writer events')
