#!/usr/bin/env python3
"""Compile current real caches and require native dynamic-zero statistics success."""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
KINDS = {"l1": ["TEST_CACHE_L1"], "offchip": [],
         "legacy": ["TEST_CACHE_L2", "TEST_CACHE_LEGACY"],
         "bypass": ["TEST_CACHE_L2", "TEST_CACHE_BYPASS"]}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def classify(return_code, text):
    if type(return_code) is not int or return_code != 0:
        raise ValueError(f"Native statistics exit was {return_code!r}")
    if text.count("CACHE_ZERO_STATISTICS_PASS") != 1:
        raise ValueError("Missing or duplicate native success marker")
    if re.search(r"\b(?:FAIL|ERROR|FATAL)\b", text.replace(r"\n", "\n"), re.IGNORECASE):
        raise ValueError("Native error marker")


def executable(name):
    selected = shutil.which(name)
    if not selected:
        raise ValueError(f"Required tool is unavailable: {name}")
    # Preserve clang++ driver spelling when it is a symlink to clang.
    return Path(selected).absolute()


def tool_environment(bsc, cxx, cc, library):
    library = library.resolve()
    if not (library / "Libraries").is_dir():
        raise ValueError("BSC library directory must contain Libraries")
    env = {key:value for key,value in os.environ.items()
           if not key.startswith(("CACHE_", "DAM_", "HWSIM_", "ELASTICY_", "BLUESPEC", "BLUETCL", "BSC_", "DYLD_", "LD_"))}
    env.update(PATH=str(bsc.parent)+os.pathsep+env["PATH"], CXX=str(cxx), CC=str(cc),
               BLUESPECDIR=str(library), BLUETCLLIBPATH=str(library/"tcllib"), LC_ALL="C", LANG="C")
    return env


def run(out, bsc, cxx, cc, library):
    out = out.resolve()
    out.mkdir(parents=True, exist_ok=False)
    hardware = ROOT / "elasticy"
    harness = hardware / "test/Cache/ZeroStatisticsHarness.bsv"
    stimulus = hardware / "test/Cache/zero_statistics_stimulus.cpp"
    sources = sorted({*hardware.joinpath("src").rglob("*.bsv"),
                      *hardware.joinpath("bsc-contrib").rglob("*.bsv"), harness, stimulus,
                      Path(__file__)})
    before = {str(p.relative_to(ROOT)): sha(p) for p in sources}
    env = tool_environment(bsc, cxx, cc, library)
    paths = sorted({str(p.parent) for p in sources if p.suffix == ".bsv"})
    common = ["-sim", "-cpp", "-aggressive-conditions", "-Xcpp", "-Wno-invalid-pp-token",
              "-D", "SIM_SCALAR_BITS=1", "-D", "HYBRID_VC", "-D", "CHIPLET_SYSTEM",
              "-D", "CHIPLET_GRID_N=1", "-D", "CHIPLET_GRID_X=4", "-D", "CHIPLET_GRID_Y=4",
              "-p", "+:"+":".join(paths)]
    tools_before={str(p):sha(p) for p in (bsc,cxx,cc)}
    library_before={str(p.relative_to(library)):sha(p) for p in sorted(library.rglob("*")) if p.is_file()}
    records = []
    for kind, defines in KINDS.items():
        directory = out/kind
        directory.mkdir()
        flags = common+[item for define in defines for item in ("-D", define)]
        flags += ["-bdir", str(directory), "-simdir", str(directory), "-info-dir", str(directory)]
        commands = [[str(bsc), *flags, "-u", "-g", "mkZeroStatisticsHarness", str(harness)],
                    [str(cxx), "-fPIC", "-c", str(stimulus), "-o", str(directory/"stimulus.o")],
                    [str(bsc), *flags, "-e", "mkZeroStatisticsHarness", "-o", str(directory/"test"),
                     "-Xc++", "-O0", str(directory/"stimulus.o")]]
        attempts = []
        with (directory/"build.log").open("w") as log:
            for command in commands:
                result = subprocess.run(command, cwd=directory, env=env, stdout=log,
                                        stderr=subprocess.STDOUT)
                attempts.append(dict(command=command, observed_exit=result.returncode))
                (directory/"compile-attempts.json").write_text(json.dumps(attempts, indent=2)+"\n")
                if result.returncode != 0:
                    raise RuntimeError(f"{kind} compile failed; see {directory/'build.log'}")
        with (directory/"run.log").open("w") as log:
            result = subprocess.run([str(directory/"test")], cwd=directory, env=env,
                                    stdout=log, stderr=subprocess.STDOUT)
        record = dict(kind=kind, observed_exit=result.returncode, log_sha256=sha(directory/"run.log"),
                      binary_sha256=sha(directory/"test"), scope="Current source native dynamic-zero statistics")
        (directory/"native-attempt.json").write_text(json.dumps(record, indent=2)+"\n")
        classify(result.returncode, (directory/"run.log").read_text())
        records.append(record)
    after = {str(p.relative_to(ROOT)): sha(p) for p in sources}
    if before != after:
        raise ValueError("Sources changed during native qualification")
    if tools_before != {str(p):sha(p) for p in (bsc,cxx,cc)} or library_before != {str(p.relative_to(library)):sha(p) for p in sorted(library.rglob("*")) if p.is_file()}:
        raise ValueError("Compiler or BSC library changed during qualification")
    (out/"result.json").write_text(json.dumps(dict(status="PASS", checks=records,
        source_before=before, source_after=after,
        tools=tools_before,
        library_files=library_before,
        compiler_environment={key:env[key] for key in ("PATH","CC","CXX","BLUESPECDIR","BLUETCLLIBPATH")}), indent=2)+"\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--bsc", default=os.environ.get("BSC", "bsc"))
    parser.add_argument("--cxx", default=os.environ.get("CXX", "clang++"))
    parser.add_argument("--cc", default=os.environ.get("CC", "clang"))
    parser.add_argument("--bluespec-dir", type=Path, help="Pinned BSC lib directory (defaults to sibling lib)")
    args = parser.parse_args()
    bsc = executable(args.bsc)
    library = args.bluespec_dir or bsc.parent.parent/"lib"
    run(args.out, bsc, executable(args.cxx), executable(args.cc), library)


if __name__ == "__main__":
    main()
