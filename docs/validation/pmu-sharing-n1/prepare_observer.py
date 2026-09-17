"""Observe frozen Bluesim PMU counters without changing RTL or scheduling."""
import hashlib
import json
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[3]
SOURCE = ROOT / 'elasticy/sim/dam/artifacts/node-cache/62af356d863c2fcbcd43f6f937069af0022b29e34d8dff191f1b6435d512b912'
BUILD = Path('/tmp/pmu-sharing-n1-observer-v2')
BSC = Path('/opt/bsc-2025.07-macos-15/lib/Bluesim')

def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()

BUILD.mkdir(exist_ok=False)
for name in ('node', 'node_bridge.o', 'stackfix.dylib'):
    shutil.copy2(SOURCE / name, BUILD / name)
shutil.copytree(SOURCE / 'cxx', BUILD / 'cxx')
p = BUILD / 'cxx/mkDamNode.cxx'
text = p.read_text()
helper = r'''
#include <cstdio>
#include <cstdlib>
namespace {
unsigned previous[3][6] = {};
unsigned long long totals[3][6] = {};
unsigned long long last_cycle = 0;
bool initialized = false;
bool running = false;
void sharing_report() {
  for (int i=0; i<3; ++i)
    std::fprintf(stderr, "PMU_SHARING pmu=%d cycle=%llu sent=%llu hosted=%llu neighbor_lines_read=%llu loaded=%llu offchip_written=%llu offchip_read=%llu\n",
      i, last_cycle, totals[i][0], totals[i][1], totals[i][2], totals[i][3], totals[i][4], totals[i][5]);
}
void sharing_sample(unsigned long long cycle, bool start, MOD_mkReconfigurablePMU_3META_COMPUTE* pmus[3]) {
  if (!initialized) { std::atexit(sharing_report); initialized = true; }
  for (int i=0; i<3; ++i) {
    auto& p = *pmus[i];
    unsigned values[6] = {
      p.INST_pmu1_pmu_cnt_tiles_sent_neighbor.METH_read(),
      p.INST_pmu1_pmu_cnt_tiles_recv_neighbor.METH_read(),
      p.INST_pmu1_pmu_cnt_neighbor_lines_read.METH_read(),
      p.INST_pmu1_pmu_cnt_tiles_loaded.METH_read(),
      p.INST_pmu1_pmu_cnt_offchip_tiles_written.METH_read(),
      p.INST_pmu1_pmu_cnt_offchip_tiles_read.METH_read()};
    for (int j=0; j<6; ++j) {
      // Hardware counters are 16-bit and never reset by reconfiguration.
      if (running) totals[i][j] += (values[j] - previous[i][j]) & 65535u;
      previous[i][j] = values[j];
    }
  }
  if (start) running = true;
  last_cycle = cycle;
}
}
'''
needle = '#include "mkDamNode.h"'
assert text.count(needle) == 1
text = text.replace(needle, needle + '\n' + helper)
needle = 'void MOD_mkDamNode::RL_end_cycle()\n{'
assert text.count(needle) == 1
text = text.replace(needle, needle + '''
  MOD_mkReconfigurablePMU_3META_COMPUTE* observed_pmus[3] = {
    &INST_sys.INST_pmu_units_0, &INST_sys.INST_pmu_units_1, &INST_sys.INST_pmu_units_2};
  sharing_sample(INST_cycle.METH_read(), INST_started.METH_whas(), observed_pmus);
''')
p.write_text(text)
subprocess.run(['clang++','-O2','-fPIC','-fbracket-depth=4096','-I'+str(BSC),'-I'+str(BUILD/'cxx'),'-c',str(p),'-o',str(p.with_suffix('.o'))], check=True)
objects = sorted((BUILD/'cxx').glob('*.o'))
subprocess.run(['clang++','-dynamiclib','-o',str(BUILD/'node.so'), *map(str,objects),str(BUILD/'node_bridge.o'),'-L'+str(BSC),'-lbskernel','-lbsprim','-lpthread'],check=True)
manifest=json.loads((SOURCE/'model.json').read_text())
manifest['artifact_sha256']={name:digest(BUILD/name) for name in ('node','node.so','stackfix.dylib')}
(BUILD/'model.json').write_text(json.dumps(manifest,indent=2)+'\n')
provenance={'frozen_model':str(SOURCE),'original_artifact_sha256':json.loads((SOURCE/'model.json').read_text())['artifact_sha256'], 'observed_artifact_sha256':manifest['artifact_sha256'], 'changed_generated_source':'mkDamNode.cxx', 'observer':'Baseline existing 16-bit counters at the hardware start command, then sample each cycle; accumulate wrap-safe totals in host memory; print at exit. No RTL/schedule changes.'}
(Path(__file__).parent/'observer-provenance.json').write_text(json.dumps(provenance,indent=2)+'\n')
print(BUILD)
