#!/usr/bin/env python3
"""Freeze audited sweep placements and source provenance; no simulation is launched."""
import argparse
import hashlib
import io
import json
import subprocess
import tarfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--source', action='append', type=Path, required=True)
    p.add_argument('--destination', type=Path, required=True)
    a = p.parse_args()
    files = {}
    provenance = {}
    grids = set()
    for source in a.source:
        source = source.resolve()
        m = json.loads((source/'step/gpt_oss_layer_manifest.json').read_text())
        n = m['flashdecode']['chiplet_count']
        assert n in (4, 16, 64) and n not in grids
        grids.add(n)
        audit = json.loads((source/'hwsim/native-link-audit.json').read_text())
        assert audit['all_cross_chiplet_neighbors']
        encoder = json.loads((source/'hwsim/encoder-comparison.json').read_text())
        image = (source/'hwsim/encoder/instructions.hex').read_bytes()
        assert hashlib.sha256(image).hexdigest() == encoder['sha256']
        assert (source/'step/instructions.hex.encoded').read_bytes() == image
        prefix = f'workloads/g{int(n**0.5)}'
        for f in (source/'step').iterdir():
            if f.is_file() and (f.suffix in ('.hex', '.json', '.pb') or f.name == 'instructions.hex.encoded' or (f.suffix == '.npy' and f.name.startswith(('MetadataGen_', 'SelectGen_')))):
                files[prefix+'/step/'+f.name] = f
        for f in (source/'hwsim').glob('*.json'):
            files[prefix+'/hwsim/'+f.name] = f
        for name in ('graph/PackedConfigs.bsv', 'encoder/instructions.hex'):
            files[prefix+'/hwsim/'+name] = source/'hwsim'/name
        provenance[prefix] = {'original_source':str(source), 'chiplets':n,
            'context':m['context'], 'instruction_sha256':encoder['sha256'],
            'neighbor_connections':audit['totals']['neighbor'], 'wide_connections':audit['totals']['wide']}
    assert grids == {4,16,64}, 'all three grids must be frozen together'
    blobs = {}
    git_info = {}
    for name, repo in [('main', ROOT), ('step_tl', ROOT/'step_tl'), ('hwsim', ROOT/'hwsim'), ('elasticy', ROOT/'elasticy')]:
        def git(*args):
            return subprocess.check_output(['git', '-C', str(repo), *args])
        git_info[name] = {'commit':git('rev-parse','HEAD').decode().strip(),
                          'status':git('status','--short').decode()}
        blobs[f'source/{name}.patch'] = git('diff','--binary','HEAD')
        for rel in git('ls-files','--others','--exclude-standard','-z').decode().split('\0'):
            if not rel: continue
            path = Path(rel)
            allowed = ((name == 'step_tl' and path.parts[0] in ('src','end_to_end')) or (name == 'main' and path.parts[0] in ('scripts','tests','example')) or (name == 'hwsim' and path.parts[0] in ('src','tests')) or (name == 'elasticy' and path.parts[0] in ('src','sim')))
            if allowed and path.suffix in ('.py','.rs','.bsv','.md','.html'):
                files[f'source/untracked/{name}/{rel}'] = repo/path
    # Include standalone orchestration entry points even when tracked; patches
    # plus recorded commits reconstruct the rest of each source repository.
    for name in ('run_neighbor_decode_sweep.py','collect_neighbor_decode_sweep.py',
                 'reproduce_gpt_oss_c8.py','check_gpt_oss_bluesim.py','audit_bounded_attention.py',
                 'audit_chiplet_links.py','freeze_neighbor_decode_sweep.py'):
        files['scripts/'+name] = ROOT/'scripts'/name
    manifest = {'scope':'Frozen synthetic-payload BSV workload replay; requires the recorded repositories and BSV/DAM dependencies. Raw simulation logs and numerical tensor values are not included.',
                'workloads':provenance, 'git':git_info, 'files':{}}
    a.destination.mkdir(parents=True,exist_ok=True)
    archive = a.destination/'neighbor-sweep-repro.tar.gz'
    with tarfile.open(archive,'w:gz',compresslevel=1) as t:
        for name,path in sorted(files.items()):
            data=path.read_bytes()
            manifest['files'][name]={'sha256':hashlib.sha256(data).hexdigest(),'bytes':len(data)}
            t.add(path,arcname=name)
        for name,data in sorted(blobs.items()):
            manifest['files'][name]={'sha256':hashlib.sha256(data).hexdigest(),'bytes':len(data)}
            info=tarfile.TarInfo(name);info.size=len(data);t.addfile(info,io.BytesIO(data))
        data=(json.dumps(manifest,indent=2)+'\n').encode()
        info=tarfile.TarInfo('manifest.json');info.size=len(data);t.addfile(info,io.BytesIO(data))
    (a.destination/'manifest.json').write_bytes(data)
    with tarfile.open(archive) as t:
        for name,expected in manifest['files'].items():
            data=t.extractfile(name).read()
            assert len(data)==expected['bytes'] and hashlib.sha256(data).hexdigest()==expected['sha256'], name
    print(f'Verified {len(manifest["files"])} files in {archive}',flush=True)

if __name__=='__main__':
    main()
