import concurrent.futures,hashlib,json,os,re,subprocess,time
from pathlib import Path
OUT=Path(__file__).resolve().parent
SIM=Path('/tmp/ramulator-reader-comparison/probe')
CONFIG=Path('/tmp/ramulator-final/hbm3.json')
env=dict(os.environ,ELASTICY_RAMULATOR_CONFIG=str(CONFIG),RAMIO_TEST_STALL='0',RAMULATOR_FABRIC_PERIOD_FS='1000000')
env.pop('RAMIO_TRACE_DIR',None)
rows=[]

def run(point):
 mib,n=point;size=mib*1024**2;tiles=size//512;log=OUT/f'{mib}MiB-{n}readers.log'
 start=time.monotonic()
 with log.open('w') as f:
  p=subprocess.run([str(SIM)],env=dict(env,RAMIO_TEST_READERS=str(n),RAMIO_TEST_TILES=str(tiles//n)),stdout=f,stderr=f)
 s=log.read_text()
 m=re.search(r'RAMIO_BSV_PASS readers=(\d+) tiles=(\d+) cycles=(\d+)',s)
 stats=re.search(r'RAMIO_STATS cycles=(\d+) bursts=(\d+) returns=(\d+)',s)
 if p.returncode or not m or not stats or int(m[1])!=n or int(m[2])!=tiles or int(stats[2])!=size//32 or int(stats[3])!=size//32:
  raise RuntimeError(f'{mib}MiB/{n} failed: '+s[-1500:])
 cycles=int(m[3])-256
 probe=re.search(r'PROBE no_offer=(\d+) backend_busy=(\d+) reservation_busy=(\d+) highwater=(\d+) cycles=(\d+)',s)
 row=dict(mib=mib,readers=n,bytes=size,tiles=tiles,cycles=cycles,gbps=size/cycles,peak_utilization=size/cycles/819.2,wall_seconds=time.monotonic()-start)
 if probe:row.update(no_offer_lane_cycles=int(probe[1]),backend_busy_lane_cycles=int(probe[2]),reservation_busy=int(probe[3]),highwater_bursts=int(probe[4]))
 return row

report=dict(fabric_period_fs=1000000,tile_bytes=512,physical_burst_bytes=32,initialization_cycles_excluded=256,config_sha256=hashlib.sha256(CONFIG.read_bytes()).hexdigest(),sim_library_sha256=hashlib.sha256(SIM.with_suffix('.so').read_bytes()).hexdigest(),scope='real BSV + HBM3 timing; fixed aggregate bytes at every reader count; synthetic request streams',rows=rows)
with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
 jobs=[pool.submit(run,(m,n)) for m in (64,256) for n in (1,2,4,8,16)]
 for job in concurrent.futures.as_completed(jobs):
  row=job.result();rows.append(row);rows.sort(key=lambda r:(r['mib'],r['readers']))
  (OUT/'results.json').write_text(json.dumps(report,indent=2)+'\n')
  print(json.dumps(row),flush=True)
print('ALL_LARGE_TRANSFER_TESTS_PASS',flush=True)
