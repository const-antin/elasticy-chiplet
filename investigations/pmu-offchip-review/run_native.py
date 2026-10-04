#!/usr/bin/env python3
"""Build isolated native PMU regressions using bsc and clang++ on PATH."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tarfile
import traceback

HERE = Path(__file__).resolve().parent


def require(condition, message):
    if not condition:
        raise ValueError(message)


def tool_paths(bsc, cxx):
    selected = {}
    for name, value in (('bsc', bsc), ('cxx', cxx)):
        found = shutil.which(value) if value else None
        require(found, f'{name} is required on PATH (or via --{name}); no native verdict was produced')
        # Preserve clang++ argv[0]: resolving its symlink to clang changes the
        # compiler driver's C++ language/link contract.
        selected[name] = str(Path(found).absolute())
    selected['path_prefix'] = str(Path(selected['bsc']).parent)
    return selected


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def traffic(text):
    rows = [dict(zip(('stores', 'reads', 'eviction_writes'), map(int, x)))
            for x in re.findall(r'^OFFCHIP_TRANSACTIONS stores=(\d+) reads=(\d+) eviction_writes=(\d+)$', text, re.M)]
    require(rows and rows[-1]['reads'] > 0 and rows[-1]['eviction_writes'] == 16,
            'Missing actual physical read and 16 eviction-write witness; grants are insufficient')
    return rows


def reject_other_failures(text, allowed_line=None):
    if allowed_line:
        text = re.sub(allowed_line, '', text, flags=re.M)
    require(not re.search(r'FAIL|FATAL|MISMATCH|Error:', text), 'Unexpected native/setup failure')


def check_pending(text, expect):
    rows = traffic(text)
    if expect == 'red':
        marker = r'^.*FAIL unresolved offchip successor emitted payload before close cycle=\d+ reads=\d+ next_valid=0.*$'
        require(re.search(marker, text, re.M), 'Pending-reader behavioral RED marker absent')
        reject_other_failures(text, marker)
    else:
        reject_other_failures(text)
        require(re.search(r'^PASS offchip pending neighbor local=9 remote=1 ', text, re.M),
                'Exact pending-reader payload/metadata GREEN marker absent')
        require(len(rows) >= 2 and rows[-1]['reads'] > rows[0]['reads'],
                'Missing pending-before-close and resolved-after-close physical read observations')
    return dict(status='RED' if expect == 'red' else 'PASS',
                physical_reads=rows[-1]['reads'], physical_transactions=rows)


def observer_times(text):
    copies = re.findall(r'MIG_PHYSICAL_NK_COMMIT time=(\d+) request_time=(\d+) vp=0 dst_set=(\d+) idx=7 requested_NK=(\d+) observed_NK=(\d+)', text)
    flips = re.findall(r'MIG_MAP_FLIP_REQUEST time=(\d+) vp=0', text)
    require(len(copies) == len(flips) == 1, 'Missing unique actual physical tail-copy and mapping-flip events')
    require(copies[0][3:] == ('0', '0'), 'Target tail did not copy NEXT_PENDING')
    return int(copies[0][0]), int(flips[0])


def check_migration(text, expect, require_hold=True):
    # The unchanged migration harness fatals in check_remote before its final
    # print_stats. RED is bound to the actual physical NK commit/map flip;
    # calibration and the matched late control separately prove traffic.
    rows = [] if expect == 'red' else traffic(text)
    copy_time, flip_time = observer_times(text)
    applied = re.findall(r'MIG_APPLY_LINK time=(\d+) branch=[TF] prev_vp=0 idx=7 NK=3 next_ref=(\d+) mapping=(\d+) tier=\d+ evicting=(\d+) evict_vp=(\d+) evict_phase=(\d+)', text)
    require(len(applied) == 1, 'Missing unique application of the real public NEXT_SET patch')
    apply_time, _, mapping, *_ = map(int, applied[0])
    require((mapping >> 11) & 1, 'Patch mapping was Invalid')
    kind = (mapping >> 10) & 1  # Kind bit, separately from Maybe.Valid at bit11.
    parked = re.findall(r'MIG_PENDING_PATCH time=(\d+) mapping=(\d+) valid=(\d+) kind=(\d+) evicting=(\d+) evict_vp=(\d+) phase=(\d+)', text)
    if expect == 'red':
        marker = r'^.*FAIL migration lost successor or tail payload.*$'
        require(re.search(marker, text, re.M), 'Migration behavioral RED marker absent')
        reject_other_failures(text, marker)
        require(kind == 0 and copy_time < apply_time <= flip_time,
                'RED lacks copied-tail < on-chip patch <= map-flip race coverage')
    else:
        reject_other_failures(text)
        require(re.search(r'^PASS migration successor local=9 remote=2 ', text, re.M),
                'Exact tail and successor payload/metadata GREEN marker absent')
        require(kind == 1 and copy_time <= flip_time < apply_time,
                'GREEN patch did not resolve through the visible off-chip mapping')
        if require_hold:
            # Tick observes post-rule state: evicting may already be False at
            # the flip while the register-file mapping still reads on-chip.
            require(any(copy_time < int(x[0]) <= flip_time and x[2:4] == ('1', '0')
                        for x in parked), 'No actual patch queued through the mapping flip')
    return dict(status='RED' if expect == 'red' else 'PASS', copy_time=copy_time,
                flip_time=flip_time, apply_time=apply_time, mapping_raw=mapping,
                mapping_kind=kind, physical_reads=rows[-1]['reads'] if rows else None,
                physical_transactions=rows, race_coverage=require_hold,
                parked_patch_observations=parked)


def clock_model(text):
    clocks = [(int(t), int(c)) for t, c in re.findall(r'MIG_CLOCK time=(\d+) cycle=(\d+) ', text)]
    require(len(clocks) >= 2, 'Missing observer clock-to-test-cycle calibration')
    (t0, c0), (t1, c1) = clocks[:2]
    require(c1 > c0 and (t1-t0) % (c1-c0) == 0, 'Invalid clock calibration')
    period = (t1-t0)//(c1-c0)
    offset = t0-period*c0
    require(period > 0 and all(t == period*c+offset for t, c in clocks),
            'Observer clock is not a single stable affine mapping')
    return period, offset


def plan_migration(calibration, late_control):
    copy_time, flip_time = observer_times(calibration)
    period, offset = clock_model(calibration)
    require((flip_time-offset) % period == 0, 'Mapping flip is not on an observed clock boundary')
    late_cycle = (flip_time-offset)//period + 10
    stimulus = re.findall(r'MIGRATION_STIMULUS cycle=(\d+) tail_vp=0 tail_idx=7 ', late_control)
    require(stimulus == [str(late_cycle)], 'Late-control stimulus disagrees with calibrated plan')
    result = check_migration(late_control, 'green', require_hold=False)
    require(clock_model(late_control) == (period, offset), 'Clock calibration changed between native runs')
    latency = result['apply_time'] - (period*late_cycle+offset)
    require(latency >= 0 and latency % period == 0, 'Nonintegral measured public-patch latency')
    target_cycle = (flip_time-offset-latency)//period
    require(copy_time < period*target_cycle+offset+latency <= flip_time,
            'Cannot derive a public stimulus inside the witnessed migration race')
    return dict(period=period, offset=offset, public_patch_latency=latency,
                target_cycle=target_cycle, late_cycle=late_cycle,
                copy_time=copy_time, flip_time=flip_time)


def source_files(root):
    return {str(p.relative_to(root)): sha(p)
            for name in ('src', 'res', 'bsc-contrib/Libraries')
            for p in sorted((root/name).rglob('*')) if p.is_file() and '.git' not in p.parts}


def historical_source(destination, variant):
    archive = HERE/'historical-source-closure.tar.gz'
    manifest = json.loads((HERE/'historical-source-closure-manifest.json').read_text())
    require(sha(archive) == manifest['archive_sha256'], 'Historical source archive hash mismatch')
    with tarfile.open(archive) as stream:
        for member in stream.getmembers():
            require(member.isfile() and not Path(member.name).is_absolute()
                    and '..' not in Path(member.name).parts, 'Unsafe source archive member')
            target = destination/member.name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(stream.extractfile(member).read())
    root = destination/'elasticy'
    require(source_files(root) == manifest['historical_source_files_sha256'], 'Historical 408-file source closure mismatch')
    require(sha(root/'Makefile') == manifest['makefile_sha256'], 'Historical Makefile hash mismatch')
    if variant != 'original':
        require(shutil.which('git'), 'git is required to apply the historical patch')
        patches = ['historical-0001-pending-reader.patch']
        if variant == 'combined':
            patches.append('historical-0002-migration-link.patch')
        for patch in patches:
            subprocess.run(['git', 'apply', str(HERE/'patches'/patch)], cwd=destination, check=True)
    proof = json.loads((HERE/'patch-apply-proof.json').read_text())
    require(sha(root/'src/SMU/BSV_PMU.bsv') == proof['historical_source_sha256'][variant],
            'Historical patched PMU hash mismatch')
    return root


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument('--historical', choices=('original', 'pending', 'combined'))
    source.add_argument('--elasticy-root', type=Path, help='Complete source checkout; copied before building')
    parser.add_argument('--output', required=True, type=Path, help='New output directory; must not exist')
    parser.add_argument('--tests', choices=('all', 'pending', 'migration'), default='all')
    parser.add_argument('--expect', choices=('red', 'green'), required=True)
    parser.add_argument('--bsc', default=os.environ.get('BSC') or shutil.which('bsc'))
    parser.add_argument('--cxx', default=shutil.which('clang++'))
    args = parser.parse_args(argv)
    tools = tool_paths(args.bsc, args.cxx)
    require(shutil.which('make'), 'make is required; no native verdict was produced')
    out = args.output.resolve()
    require(not any(c.isspace() for c in str(out)), 'Use an output path without whitespace for the Make/BSC wrapper contract')
    out.mkdir(parents=True, exist_ok=False)
    result = dict(status='RUNNING', expected=args.expect, tests=args.tests,
                  main_native_validation_claimed=False, full1152_gate='SEPARATE_PENDING')
    def save():
        (out/'result.json').write_text(json.dumps(result, indent=2)+'\n')
    save()
    try:
        if args.historical:
            root = historical_source(out/'source', args.historical)
        else:
            root = out/'source/elasticy'
            root.mkdir(parents=True)
            for name in ('src', 'res', 'bsc-contrib'):
                require((args.elasticy_root/name).is_dir(), f'Missing source dependency: {name}')
                shutil.copytree(args.elasticy_root/name, root/name)
            shutil.copy2(args.elasticy_root/'Makefile', root/'Makefile')
        for top in ('PMUOffchipPendingNeighborTest', 'PMULinkMigrationTest'):
            (root/'test').mkdir(exist_ok=True)
            shutil.copy2(HERE/'native'/f'{top}.bsv', root/'test'/f'{top}.bsv')
        before = source_files(root)
        env = {k:v for k,v in os.environ.items() if not k.startswith(('DAM_', 'CACHE_', 'HWSIM_', 'MEMORY_'))}
        cxx = tools['cxx']
        bsc = tools['bsc']
        env.update(BSC=bsc, CXX=cxx, CC=cxx, PMU_REAL_CXX=cxx, LC_ALL='C', GHCRTS='-K3G', OMP_NUM_THREADS='1')
        env['PATH'] = tools['path_prefix']+':'+env['PATH']
        native = out/'native';native.mkdir()
        result.update(source_before=before, pmu_source_sha256=before['src/SMU/BSV_PMU.bsv'],
                      harness_sha256={p.name:sha(p) for p in (HERE/'native').iterdir() if p.is_file()},
                      macro_contract=['SIM_SCALAR_BITS=4', 'DAM_RUNTIME_KNOBS'],
                      flags=dict(native_optimization=0, class_workers=1, jobs=1),
                      bsc_version=subprocess.check_output([bsc, '-v'], env=env, text=True),
                      cxx_version=subprocess.check_output([cxx, '--version'], env=env, text=True))
        save()
        with (out/'build.log').open('w') as stream:
            for name in ('node_bridge', 'migration_stimulus'):
                subprocess.run([cxx, '-fPIC', '-O0', '-c', str(HERE/'native'/f'{name}.cpp'), '-o', str(native/f'{name}.o')], env=env, stdout=stream, stderr=subprocess.STDOUT, check=True)
            tops = ['PMUOffchipPendingNeighborTest', 'PMULinkMigrationTest'] if args.tests == 'all' else [ 'PMUOffchipPendingNeighborTest' if args.tests == 'pending' else 'PMULinkMigrationTest']
            for top in tops:
                wrapper = cxx if top == 'PMUOffchipPendingNeighborTest' else str(HERE/'native/observer_cxx.py')
                objects = [native/'node_bridge.o'] + ([native/'migration_stimulus.o'] if top == 'PMULinkMigrationTest' else [])
                link = '-parallel-sim-link 1 -Xc -lm -Xc++ -O0 -Xc++ -fbracket-depth=4096 +RTS -K3G -RTS -cpp ' + ' '.join('-Xl '+shlex.quote(str(p)) for p in objects)
                command = ['make', 'b_compile_mono', 'b_link', f'TOPFILE=test/{top}.bsv', f'TOPMODULE=mk{top}', 'NPROC=1', 'BDPI=0', 'BDPI_SRCS=', 'BSC_DEFS=-D SIM_SCALAR_BITS=4 -D DAM_RUNTIME_KNOBS', f'BSC_CXX_WRAPPER={wrapper}', f'BSC_LINK_FLAGS={link}']
                result.setdefault('build_commands', {})[top] = command;save()
                subprocess.run(command, cwd=root, env=env, stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=14400)
        require(source_files(root) == before, 'Source changed during native build')
        def run(top, name, cycle=0, control=False):
            directory=out/name;directory.mkdir()
            binary=root/'build/bin'/f'mk{top}_b_sim'
            require(binary.is_file() and Path(str(binary)+'.so').is_file(), 'Compiled simulator or companion .so missing; setup failure')
            with (directory/'run.log').open('w') as stream:
                child=subprocess.run([str(binary)], cwd=root, env=env|{'PMU_MIGRATION_PATCH_CYCLE':str(cycle)}, stdout=stream, stderr=subprocess.STDOUT, timeout=300)
            require(child.returncode >= 0, 'Native simulator terminated by signal')
            if args.expect == 'green' or control:require(child.returncode == 0, 'Native GREEN/control simulator exited nonzero')
            require(source_files(root) == before, 'Source changed during native run')
            text=(directory/'run.log').read_text()
            result.setdefault('runs', {})[name] = dict(exit_code=child.returncode, log_sha256=sha(directory/'run.log'), binary_sha256=sha(binary), library_sha256=sha(Path(str(binary)+'.so')))
            save();return text
        if 'PMUOffchipPendingNeighborTest' in tops:
            result['pending'] = check_pending(run('PMUOffchipPendingNeighborTest', 'pending'), args.expect);save()
        if 'PMULinkMigrationTest' in tops:
            calibration=run('PMULinkMigrationTest', 'migration-calibration', control=True)
            reject_other_failures(calibration)
            require('MIGRATION_CALIBRATION_COMPLETE' in calibration, 'Calibration setup did not complete')
            require(re.search(r'^OFFCHIP_TRANSACTIONS stores=0 reads=0 eviction_writes=16$', calibration, re.M),
                    'Calibration lacks the actual 16 eviction-write witness')
            _, flip=observer_times(calibration);period, offset=clock_model(calibration)
            late_cycle=(flip-offset)//period+10
            late=run('PMULinkMigrationTest', 'migration-late-control', late_cycle, control=True)
            plan=plan_migration(calibration, late)
            result['migration_plan']=plan;result['late_control']=check_migration(late, 'green', require_hold=False);save()
            target=run('PMULinkMigrationTest', 'migration-targeted', plan['target_cycle'])
            result['migration']=check_migration(target, args.expect);save()
        result.update(status='PASS_EXPECTED_RED' if args.expect == 'red' else 'PASS', source_after=source_files(root), source_guard='PASS')
        save();print(result['status'])
    except Exception:
        result.update(status='SETUP_OR_REGRESSION_FAILURE', error=traceback.format_exc());save();raise


if __name__ == '__main__':
    main()
