"""Verify the address engine makes progress with its production file adapter."""
from pathlib import Path
import os
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
hardware = root / 'hardware'
with tempfile.TemporaryDirectory(prefix='address-write-file-') as directory:
    out = Path(directory)
    paths = sorted({str(p.parent) for p in (hardware / 'src').rglob('*.bsv')})
    common = ['bsc', '-sim', '-cpp', '-aggressive-conditions', '-bdir', directory,
              '-simdir', directory, '-info-dir', directory, '-p', ':'.join(['+', *paths])]
    source = root / 'tests/fixtures/address_write_file/AddressWriteFileProbe.bsv'
    for flags in (['-u', '-g', 'mkAddressWriteFileProbe', str(source)],
                  ['-e', 'mkAddressWriteFileProbe', '-Xc++', '-O0', '-o', str(out / 'probe')]):
        result = subprocess.run(common + flags, env=dict(os.environ, LC_ALL='C'), capture_output=True, text=True)
        if result.returncode:
            raise SystemExit(result.stdout + result.stderr)
    (out / '122.hex').write_text('89abcdef\n')
    for mocked in (False, True):
        if mocked:
            (out / '123.hex').write_text('preserve existing tensor image\n')
        result = subprocess.run([str(out / 'probe'), *(['+mock-tensor-writes'] if mocked else [])],
                                cwd=out, capture_output=True, text=True)
        print(result.stdout)
        assert result.returncode == 0 and 'PASS writer memory progress' in result.stdout
        expected = 'preserve existing tensor image\n' if mocked else '00000011\n00000022\n'
        assert (out / '123.hex').read_text() == expected
        assert result.stdout.count('[AW_TRACE') == 2
        assert result.stdout.count('[AW_END') == 1
        print(f'PASS mocked={mocked}: file contents, real metadata read, writer events')
