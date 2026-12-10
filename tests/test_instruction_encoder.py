"""Ordering/failure checks and a real Bluesim serialization equivalence test."""
from pathlib import Path
import shutil
import subprocess
import sys

import pytest

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"
sys.path.insert(0, str(SCRIPTS))
import encode_packed_chunks as encoder


def generated(order=(7, 2, 9)):
    return ('package PackedConfigs;\n' + ''.join(
        f'ReconfigurableTEST_Config config_{i} = ReconfigurableTEST_Config {{ value: {i} }};\n'
        for i in sorted(order)) + '(* synthesize *)\nmodule mkPackedConfigsSmoke(Empty);\n' + ''.join(
        f'encoder.writeInstruction(tagged Tag_TEST config_{i});\n' for i in order) + 'endmodule\nendpackage\n')


def test_keeps_context_emission_order_instead_of_record_order():
    _, records, entries = encoder.split_records(generated())
    assert list(records) == [2, 7, 9]
    assert [index for _, index in entries] == [7, 2, 9]


@pytest.mark.parametrize('change', [
    lambda text: text.replace('config_9);', 'config_7);'),
    lambda text: text.replace('config_9);', 'config_10);'),
    lambda text: text.replace('encoder.writeInstruction(tagged Tag_TEST config_9);', ''),
    lambda text: text.replace('ReconfigurableTEST_Config config_9 =', 'ReconfigurableTEST_Config config_7 ='),
])
def test_rejects_lost_duplicate_or_unknown_instructions(change):
    with pytest.raises(ValueError):
        encoder.split_records(change(generated()))


@pytest.mark.parametrize('contents', ['', '00000002\n00\n', '00000001\nxx\n', '00000002\n00\n0000\n'])
def test_rejects_truncated_or_malformed_output(tmp_path, contents):
    p = tmp_path/'instructions.hex'
    p.write_text(contents)
    with pytest.raises(ValueError):
        encoder.read_payload(p, 2)


def test_failed_compile_does_not_publish_partial_program(tmp_path, monkeypatch):
    packed = tmp_path/'PackedConfigs.bsv'
    packed.write_text(generated())
    output = tmp_path/'out'
    output.mkdir()
    target = output/'instructions.hex'
    target.write_text('previous complete program\n')
    def failed(cmd, **kwargs):
        if 'b_compile_mono' in cmd or 'v_compile' in cmd:
            raise subprocess.CalledProcessError(1, cmd)
        return subprocess.CompletedProcess(cmd, 0)
    monkeypatch.setattr(encoder.subprocess, 'run', failed)
    with pytest.raises(subprocess.CalledProcessError):
        encoder.encode(packed, output, env={'LC_ALL': 'C'})
    assert target.read_text() == 'previous complete program\n'


@pytest.mark.skipif(shutil.which('bsc') is None, reason='Bluespec compiler not installed')
def test_bluesim_matches_pack_across_word_boundaries(tmp_path):
    # Exercise exact words, partial leading words/nibbles, very wide records,
    # high/low set bits, zero and unused union-style padding. No project layout
    # assumptions: this protects serialization when the instruction type grows.
    widths = [32, 33, 63, 64, 65, 4407, 8192]
    src = 'package WordWidths;\n'
    for width in widths:
        src += encoder.WORD_WRITER.replace('writePackedWords', f'writeWords{width}').replace(
            'AnyGroupConfig', f'Bit#({width})')
    src += '(* synthesize *)\nmodule mkWordWidths(Empty);\n rule encode;\n File fh <- $fopen("compare.hex", "w");\n'
    for width in widths:
        for name, expr in [('pattern', ''),
                           ('zero', '0'), ('unused', '?')]:
            # fromInteger truncates explicitly so the smallest test also fits.
            if name == 'pattern':
                expr = f'fromInteger((2**{width-1}) + {0x2bcdef01})'
            var = f'v{width}_{name}'
            src += f' Bit#({width}) {var} = {expr};\n $fwrite(fh, "%h\\n", pack({var}));\n writeWords{width}(fh, {var});\n'
    src += ' $fclose(fh); $finish(0);\n endrule\nendmodule\nendpackage\n'
    source = tmp_path/'WordWidths.bsv'
    source.write_text(src)
    bsc = shutil.which('bsc')
    common = [bsc, '-sim', '-bdir', str(tmp_path), '-simdir', str(tmp_path), '-unspecified-to', '0']
    with (tmp_path/'build.log').open('w') as log:
        for cmd in [common + ['-u', '-g', 'mkWordWidths', str(source)],
                    common + ['-e', 'mkWordWidths', '-o', str(tmp_path/'encoder')],
                    [str(tmp_path/'encoder')]]:
            subprocess.run(cmd, cwd=tmp_path, stdout=log, stderr=subprocess.STDOUT, check=True)
    lines = (tmp_path/'compare.hex').read_text().splitlines()
    assert len(lines) == len(widths)*3*2
    assert lines[::2] == lines[1::2]
    # Independently compile the same values to Verilog and collect its folded
    # constants. This covers both production backends against native %h pack().
    rtl_dir = tmp_path/'rtl'
    rtl_dir.mkdir()
    rtl_source = 'package ConstantWidths;\n'
    for width in widths:
        rtl_source += (f'(* synthesize *)\nmodule mkConstant{width}(Empty);\n'
                       ' rule emit;\n File fh <- $fopen("unused.hex", "w");\n'
                       ' $fwrite(fh, "%08h\\n", 32\'d3);\n')
        for expr in [f'fromInteger((2**{width-1}) + {0x2bcdef01})', '0', '?']:
            rtl_source += (f' begin Bit#({width}) value = {expr};\n'
                           ' $fwrite(fh, "%h\\n", pack(value)); end\n')
        rtl_source += ' $fclose(fh); $finish(0);\n endrule\nendmodule\n'
    rtl_source += 'endpackage\n'
    source = tmp_path/'ConstantWidths.bsv'
    source.write_text(rtl_source)
    with (tmp_path/'rtl-build.log').open('w') as log:
        subprocess.run([bsc, '-u', '-verilog', '-bdir', str(rtl_dir), '-vdir', str(rtl_dir),
                        '-unspecified-to', '0', '-g', 'mkConstant32', str(source)],
                       cwd=tmp_path, stdout=log, stderr=subprocess.STDOUT, check=True)
    for index, width in enumerate(widths):
        actual = encoder.extract_constants((rtl_dir/f'mkConstant{width}.v').read_text(), 3)
        assert actual == lines[::2][index*3:index*3+3]


def test_literal_extraction_keeps_leading_zeros_and_order():
    rtl = r'''$fwrite(fh, "%08h\n", 32'd3);
      $fwrite(fh, "%h\n", 33'h1_0000_0001);
      $fwrite(fh, "%h\n", 33'b1);
      $fwrite(fh, "%h\n", 33'd0);'''
    assert encoder.extract_constants(rtl, 3) == ['100000001', '000000001', '000000000']


@pytest.mark.parametrize('payload', [
    "33'hx", "33'h200000000", "33'h1 + 1", "value", "f(33'h1)", "33'b2",
])
def test_literal_extraction_rejects_unknown_dynamic_or_overflow_values(payload):
    rtl = r'''$fwrite(fh, "%08h\n", 32'd1); $fwrite(fh, "%h\n", ''' + payload + ');'
    with pytest.raises(ValueError):
        encoder.extract_constants(rtl, 1)


@pytest.mark.parametrize('rtl', [
    r'''$fwrite(fh, "%08h\n", 32'd2); $fwrite(fh, "%h\n", 33'h1);''',
    r'''$fwrite(fh, "%08h\n", 32'd1); $fwrite(other, "%h\n", 33'h1);''',
    r'''$fwrite(fh, "%08h\n", 32'd1); $fwrite(fh, "%08h\n", 33'h1);''',
    r'''$fwrite(fh, "%08h\n", 32'd2); $fwrite(fh, "%h\n", 33'h1); $fwrite(fh, "%h\n", 32'h1);''',
])
def test_literal_extraction_rejects_inconsistent_stream(rtl):
    with pytest.raises(ValueError):
        encoder.extract_constants(rtl, 1)
