"""Relink independently synthesized models against a private inline Bluesim kernel.

The installed BSC and the socket backend are never modified. The pinned upstream
source archive retains its COPYING file in each native build directory.
"""
import fcntl
import hashlib
import json
from pathlib import Path
import platform
import subprocess
import tarfile
import urllib.request
from build import ROOT, digest, tool, encode

REVISION = '63665af'
ARCHIVE_SHA256 = '29109f5ec63a440400933ccac4489f97e82086d5ead7d80fff184d43f9b0ff76'


def upstream():
    archive = ROOT/'artifacts'/f'bsc-{REVISION}.tar.gz'
    archive.parent.mkdir(parents=True, exist_ok=True)
    with archive.with_suffix('.lock').open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not archive.exists():
            temporary = archive.with_suffix('.download')
            urllib.request.urlretrieve(f'https://api.github.com/repos/B-Lang-org/bsc/tarball/{REVISION}', temporary)
            if digest(temporary) != ARCHIVE_SHA256:
                raise RuntimeError('pinned Bluesim source archive checksum mismatch')
            temporary.replace(archive)
        if digest(archive) != ARCHIVE_SHA256:
            raise RuntimeError('pinned Bluesim source archive checksum mismatch')
    # Read directly from the verified archive; do not trust a mutable checkout.
    with tarfile.open(archive) as tar:
        return {str(Path(m.name).relative_to(Path(m.name).parts[0])): tar.extractfile(m).read()
                for m in tar.getmembers() if m.isfile() and
                ('/src/bluesim/' in m.name or m.name.endswith('/COPYING'))}


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise RuntimeError(f'Bluesim patch no longer applies uniquely: {old[:80]}')
    return text.replace(old, new)


def patched_sources(source):
    kernel = source['src/bluesim/kernel.cxx'].decode()
    start = kernel.index('  /* setup simulation thread infrastructure */')
    end = kernel.index('  return simHdl;', start)
    kernel = kernel[:start] + '  pthread_mutex_init(&(simHdl->sim_mutex), NULL);\n' + kernel[end:]
    start = kernel.index('  /* trigger the simulation queue thread to end */')
    end = kernel.index('  simHdl->model->destroy_model();', start)
    kernel = kernel[:start] + '  pthread_mutex_destroy(&(simHdl->sim_mutex));\n' + kernel[end:]
    start = kernel.index('  /* in case there was no bk_sync()')
    end = kernel.index('  return BK_SUCCESS;', kernel.index('  /* handle the synchronous case */', start))
    kernel = kernel[:start] + '''  if (async) return BK_ERROR; // this private kernel only supports inline execution
  simHdl->sim_running = true;
  simHdl->force_halt = false;
  while (simHdl->sim_running && !simHdl->sim_shutting_down && simHdl->queue->size())
    simHdl->queue->execute(simHdl);
  simHdl->sim_running = false;
''' + kernel[end:]
    kernel = replace_once(kernel, '  pause_sim(simHdl);\n  if (simHdl->sim_shutting_down)',
                          '  // Return to the host at the end of this timeslice.\n  if (simHdl->sim_shutting_down)')
    prim = source['src/bluesim/prim_ops.cxx'].decode()
    prim = prim.replace('static std::vector', 'static thread_local std::vector')
    prim = replace_once(prim, 'static unsigned int* current_return_data',
                        'static thread_local unsigned int* current_return_data')
    display = source['src/bluesim/dollar_display.cxx'].decode()
    display = '#include <cstdio>\nextern FILE* native_log();\nextern const char* native_filename(const char*);\n' + display
    display = display.replace('fopen(filename->c_str(),', 'fopen(native_filename(filename->c_str()),')
    display = display.replace('FileTarget dest(stdout);', 'FileTarget dest(native_log());')
    display = replace_once(display, '// We can close any files, but the system does that for us.',
        '''for (size_t i=3; i<fdfiles.size(); ++i) if (fdfiles[i]) fclose(fdfiles[i]);
    for (size_t i=1; i<mcdfiles.size(); ++i) if (mcdfiles[i]) fclose(mcdfiles[i]);''')
    display = display.replace('result.push_back( fdfiles[key - fdbase] )',
                              'result.push_back( key == 0x80000001 ? native_log() : fdfiles[key - fdbase] )')
    display = display.replace('result.push_back( mcdfiles[position] )',
                              'result.push_back( position == 0 ? native_log() : mcdfiles[position] )')
    display = replace_once(display, 'static VLFiles vlfile ;', '''static thread_local VLFiles* selected_files = nullptr;
#define vlfile (*selected_files)
void* native_files_create() { return new VLFiles; }
void native_files_select(void* p) { selected_files = static_cast<VLFiles*>(p); }
void native_files_destroy(void* p) { delete static_cast<VLFiles*>(p); selected_files = nullptr; }''')
    # Use the system allocator instead of Bluesim's process-global freelists.
    memory = '''#include <cstddef>
void init_mem_allocator() {}
void shutdown_mem_allocator() {}
void* alloc_mem(unsigned int n) { return new unsigned int[n]; }
void free_mem(void* p, unsigned int) { delete[] static_cast<unsigned int*>(p); }
'''
    queue = source['src/bluesim/event_queue.cxx'].decode()
    queue = '#include "bluesim_kernel_api.h"\n' + queue
    queue = replace_once(queue, '  while (count > 0)', '  while (count > 0 && bk_is_running(simHdl))')
    return {'kernel.cxx': kernel, 'event_queue.cxx': queue, 'prim_ops.cxx': prim,
            'dollar_display.cxx': display, 'mem_alloc.cxx': memory}


def build_native(model):
    model = Path(model).resolve()
    manifest = json.loads(model.with_name('model.json').read_text())
    if f'build {REVISION}' not in manifest['identity']['compiler']:
        raise RuntimeError(f'native kernel currently requires BSC build {REVISION}')
    interpreter = tool('bluetcl')
    library = Path(subprocess.check_output([interpreter], input='puts $env(BLUESPECDIR)\n', text=True).strip())/'Bluesim'
    objects = sorted(model.parent.joinpath('sim').glob('*.o'))
    if not objects: raise RuntimeError(f'missing generated model objects: {model}')
    inputs = [Path(__file__), ROOT/'native/instance.cpp', *objects,
              library/'libbskernel.a', library/'libbsprim.a']
    identity = dict(source=ARCHIVE_SHA256, platform=platform.platform(),
                    compiler=subprocess.check_output([tool('c++'), '--version'], text=True),
                    files={str(p): digest(p) for p in inputs})
    key = hashlib.sha256(json.dumps(identity, sort_keys=True).encode()).hexdigest()
    cache = ROOT/'artifacts/native'; cache.mkdir(parents=True, exist_ok=True)
    build = cache/key; result = build/'operator.dylib'
    with (cache/(key+'.lock')).open('w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        receipt = build/'native.json'
        if receipt.exists() and result.exists() and json.loads(receipt.read_text())['sha256'] == digest(result):
            return result
        build.mkdir(exist_ok=True)
        source = upstream()
        for name, content in source.items():
            if name.endswith('.h') or name == 'COPYING':
                (build/Path(name).name).write_bytes(content)
        # Generated objects must use exactly the primitive layout we compile.
        for header in library.glob('*.h'):
            if header.name == 'bluesim_systemc.h': continue
            candidate = build/header.name
            if candidate.exists() and candidate.read_bytes() != header.read_bytes():
                raise RuntimeError(f'installed Bluesim header differs from pinned kernel: {header.name}')
        (build/'version.h').write_text('static const char* version_name = "2026.07.1";\n')
        overrides = patched_sources(source)
        overrides['instance.cpp'] = (ROOT/'native/instance.cpp').read_text()
        compiled = []
        with (build/'build.log').open('w') as log:
            for name, content in overrides.items():
                path = build/name; path.write_text(content)
                obj = path.with_suffix('.o'); compiled.append(obj)
                subprocess.run([tool('c++'), '-std=c++17', '-O2', '-fPIC', '-fno-rtti', '-fvisibility=hidden',
                                '-I', str(build), '-I', str(library), '-c', str(path), '-o', str(obj)],
                               stdout=log, stderr=subprocess.STDOUT, check=True)
            exports = ['native_abi','native_create','native_error','native_step','native_destroy']
            if platform.system() == 'Darwin':
                symbols = build/'exports.txt'; symbols.write_text(''.join('_'+s+'\n' for s in exports))
                flags = ['-dynamiclib', '-Wl,-exported_symbols_list,'+str(symbols)]
            else:
                symbols = build/'exports.map'; symbols.write_text('{ global: '+'; '.join(exports)+'; local: *; };\n')
                flags = ['-shared', '-Wl,-Bsymbolic', '-Wl,--version-script='+str(symbols)]
            subprocess.run([tool('c++'), *flags, '-o', str(result), *map(str, objects+compiled),
                            str(library/'libbskernel.a'), str(library/'libbsprim.a'), '-lpthread'],
                           stdout=log, stderr=subprocess.STDOUT, check=True)
        receipt.write_text(json.dumps(dict(identity=identity,sha256=digest(result)), indent=2)+'\n')
    return result


def localize_files(nodes, data_dir, scalar_bits=4, pmu_sets=128):
    """Use slot zero in each IO instance's private file namespace.

    Derive the packed field mask using production BSV pack, never a hardcoded
    ABI offset. Only the filename changes; request addresses/latency stay real.
    """
    if not any(n['kind']=='AddressStream' for n in nodes): return nodes
    directory=ROOT/'artifacts/native-file-abi'/f'{scalar_bits}-{pmu_sets}'
    directory.mkdir(parents=True,exist_ok=True)
    path=directory/'OperatorConfigs.bsv'
    source='''package OperatorConfigs;
import Configs::*;
(* synthesize *) module mkOperatorConfigs(Empty);
rule emit;
  AddressStreamCfg c = unpack(0);
  Maybe#(ReconfigurableIOUnitConfig) zero = tagged Valid (tagged Tag_AddressStream c);
  c.file_path_id = -1;
  Maybe#(ReconfigurableIOUnitConfig) ones = tagged Valid (tagged Tag_AddressStream c);
  Bit#(16384) mask = zeroExtend(pack(zero) ^ pack(ones));
  $display("OPCONFIG 0 %h", mask);
  $finish(0);
endrule
endmodule
endpackage
'''
    with (directory/'lock').open('w') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX)
        if not path.exists() or path.read_text()!=source: path.write_text(source)
        encoded=encode(path,scalar_bits,pmu_sets)
    mask=int(next(line.split()[2] for line in encoded.splitlines() if line.startswith('OPCONFIG ')),16)
    shift=(mask & -mask).bit_length()-1
    if mask>>shift != 0xffffffff: raise RuntimeError('unexpected BSV file ID mask')
    result=[]
    for node in nodes:
        node=dict(node)
        if node['kind']=='AddressStream':
            bits=sum(w<<(32*i) for i,w in enumerate(node['config']))
            file_id=(bits & mask)>>shift
            if file_id & 0x80000000: raise ValueError('native AddressStream requires a real file ID')
            bits &= ~mask
            node.update(config=[(bits>>(32*i))&0xffffffff for i in range(512)],
                        file_path=str(Path(data_dir).resolve()/f'{file_id}.hex'),original_file_id=file_id)
        result.append(node)
    return result


if __name__ == '__main__':
    import sys
    print(build_native(sys.argv[1]))
