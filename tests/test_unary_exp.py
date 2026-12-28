"""Check the real 16-bit UnaryMap datapath against a double-precision reference."""
import math
import os
from pathlib import Path
import struct
import subprocess


def expected(bits):
    x = struct.unpack(">f", struct.pack(">I", bits << 16))[0]
    if math.isnan(x):
        return 0x7FC0
    if x > 89:
        return 0x7F80
    y = math.exp(x)
    if y < 2.0**-126:
        return round(y * 2.0**133)
    mantissa, power = math.frexp(y)
    return min(0x7F80, ((power + 125) << 7) + round(mantissa * 256))


def test_unary_exp(tmp_path):
    root = Path(__file__).resolve().parents[1] / "hardware"
    paths = sorted({str(p.parent.relative_to(root)) for p in (root / "src").rglob("*.bsv")})
    bsc = os.environ.get("BSC", "bsc")
    env = dict(os.environ, LC_ALL="C", LANG="C", GHCRTS="-K3G")
    common = ["-p", ":".join(paths + ["test", "+"]), "-bdir", tmp_path,
              "-simdir", tmp_path, "-info-dir", tmp_path, "-D", "SIM_SCALAR_BITS=16"]
    subprocess.run([bsc, "-u", "-sim", "-cpp", "-Xcpp", "-Wno-invalid-pp-token",
                    "-aggressive-conditions", *common, "-g", "mkUnaryExpTest",
                    "test/UnaryExpTest.bsv"], cwd=root, env=env, check=True)
    sim = tmp_path / "unary_exp"
    subprocess.run([bsc, "-sim", "-e", "mkUnaryExpTest", *common, "-Xc++", "-O0",
                    "-o", sim], cwd=root, env=env, check=True)
    output = subprocess.check_output([sim], cwd=root, text=True, timeout=60)
    data = [line.split() for line in output.splitlines() if line.startswith("EXP ")]
    assert len(data) == 256
    for page, (_, index, cycle, tile) in enumerate(data):
        assert int(index) == page
        assert int(cycle) == int(data[0][2]) + page
        result = int(tile, 16)
        for lane in range(256):
            bits = page * 256 + lane
            assert (result >> (16 * lane)) & 0xFFFF == expected(bits), hex(bits)
