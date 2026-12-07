from pathlib import Path
import json,shutil,tarfile,hashlib,datetime
D=Path(__file__).resolve().parent;A=Path('/Users/hossfeld/Documents/ChatGPT/Elasticy-Chiplet Paper/outputs/llama-placed-scan-scaling/diagnosis-20261203');H=Path('/tmp/llama128-tile-merge-20261202/hwsim');B=Path('/tmp/llama-r7-scaling-20261129')
files=['retarget-batch-tests.log','retarget-batch-build.log','512-batch-transition.json','pack512_batch.py','finish512_batch.py','complete_packed_batch.py','resume_placed_waiting_program.py','preserve_diagnosis.py','plot_qkv64_backpressure.py','qkv64-ooc.json','residual_norm-chain-64.json','residual_norm-chain-128.json','final_residual-chain-64.json','final_residual-chain-128.json']
for name in files:shutil.copy2(D/name,A/name)
shutil.copy2(D/'batch-compiler/compiler.json',A/'repair-compiler.json')
# Preserve the exact newest source and both generated-protobuf input schemas.
with tarfile.open(A/'repaired-compiler-source.tar.gz','w:gz') as t:
 for name in ['src','bsv_runtime','Cargo.toml','Cargo.lock','build.rs']:t.add(H/name,arcname='hwsim/'+name)
 t.add(D/'schema',arcname='schema')
 t.add(B/'compiler-fast-20261130/hwsim/step_perf_ir/proto',arcname='test-schema/proto')
 for variant in ['lane-compiler','crossing-compiler','batch-compiler']:t.add(D/variant/'compiler.json',arcname='compiler-variants/'+variant+'/compiler.json')
 for name in ['packing_annealer.before-retarget-batch.rs','placer.before-crossing-index.rs','phased_pnr.before-crossing-index.rs']:t.add(D/name,arcname='compiler-variants/backups/'+name)
state={'recorded_utc':datetime.datetime.now(datetime.timezone.utc).isoformat(),'local':{}}
for name in ['lane-packing-256.json','pack512-batch.json','finish512-batch.json','placed-restart-v3-state.json']:
 state['local'][name]=json.loads((D/name).read_text())
(A/'repair-progress.json').write_text(json.dumps(state,indent=2))
p=A/'findings.txt';s=p.read_text();s=s.replace('encoding is active.','all 300910 configurations have been encoded and the OOC input is hash-verified on Lagos.')
extra='''
Additional 64 trace detail: G1627 (original StepDeparallelize20871) joins128 A tiles then128 B tiles. Its B input accepts4tiles by1630, then resumes2250 (620cycle gap) while A finishes2210. The shared B broadcast G1620 stalls570cycles and the later QKV activation operand G4298 has observed II7.51. In the accepted OOC run the same Reassemble produces256tiles plus End at1294..1552, mean interval1.0078125, maximum3. Thus it is not an inherently620cycle Reassemble operation. The placed trace locates transport/downstream backpressure; it does not isolate each router's service latency.

Additional 128 tail: the backward latest-input path through residual/norm contains51consecutive single-tile-input groups, from G8669 at14784 to G36729 at16228:1444cycles. These include reductions, broadcasts and metadata operations; this is not1444cycles of arithmetic alone and not51cross-chiplet hops. The figures and chain JSON retain individual events.

512 repair performance: batched whole-group retargeting reuses the score index across32successive strict-overflow improvements, preserves first-improvement order and checks the resulting full score.25packing tests pass, including reference sequence comparisons. Existing fallback evacuation uses the normal allocator and capacity checks. The original live256placement is not restarted. The newest512 compiler is recorded in repair-compiler.json; zero overflow/final placement must still be checked in current state.

Queue recovery: old256/512failure and readiness markers are preserved in controller-before-active-repair-wait-20261204 on Lagos. A new resume-safe placed dispatcher revalidates and reuses the four completed cases, then waits for the repaired validated programs and successful OOC. It cannot launch the old256program. The OOC dispatcher retains64workers and the shared serial simulation slot. No live simulation was duplicated or restarted by this queue recovery.
'''
if 'Additional 64 trace detail:' not in s:s+=extra
p.write_text(s)
(A/'reproduction-notes.txt').write_text('''This directory contains the trace-derived diagnosis, plots, exact repaired compiler source, regression fixtures/logs, and current repair state. Original failed audits are retained; gap-explanations.json is a supplemental explanation, not an overwritten pass flag.

Recreate plots by putting groups-64/128.json, ports-64/128.json.gz, SRAM evidence and qkv64-ooc.json beside the plotting scripts. Set their output directory A/O to the desired destination. Python requires matplotlib and numpy. plot_mbu_gap_budget.py reproduces the execution-wide budget; plot_phase_delay.py the critical phase events; plot_qkv64_backpressure.py the64QKV detail; plot_bottleneck.py the shared storage evidence. Observed II includes backpressure, and OOC uses independent units and one-cycle channels.

Compiler source: unpack repaired-compiler-source.tar.gz. HWSIM_STEP_PERF_IR selects schema for production; test-schema includes the additive fields needed by older unit fixtures. Set PROTOC and PYO3_PYTHON to available tools. Cargo release tests used filters buffer_partition_inversions, packed_packing::annealer::tests and the phase boundary tests recorded in crossing-index-tests.log. Exact tool invocations and environments are retained in the run logs and pipeline scripts. Build pnr with the production schema, not the test-only schema.

Real Bluespec regressions: NestedPartitionInversionTest.bsv and LargeParentBoundTest.bsv, with test_nested_bsv.py/test_lane_bound_bsv.py, use the saved campaign PMU/Meta source (hashes in nested-partition-regression.json), the qualified BSC compiler,128MiB compiler stack and -Xc++ -O0. Sources and include paths in those scripts identify the retained hardware snapshot. Negative controls reproduce the blocked nested partition; positive controls check exact order/stops/End and no spill. These are not substitutes for full layer acceptance.

Do not blindly rerun pipeline launchers: they own case directories, locks and failure archives. Existing process states are recorded in repair-progress.json. The live256OOC worker and current packing/placement must be checked before any restart. Final simulation acceptance still requires completion/End/quiet, exact traffic and hash/address audits.
''')
h={str(p.relative_to(A)):hashlib.sha256(p.read_bytes()).hexdigest() for p in A.rglob('*') if p.is_file() and p.name!='files-sha256.json'};(A/'files-sha256.json').write_text(json.dumps(h,indent=2));print('Preserved',len(h),'artifacts')
