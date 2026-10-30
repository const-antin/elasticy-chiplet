import fcntl,time
from pathlib import Path
with Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029/validation/hardware-slot-0.lock').open('a') as lock:
 fcntl.flock(lock,fcntl.LOCK_EX)
 while Path('/proc/3248400').exists():
  if Path('/proc/3248400/stat').read_text().split(') ',1)[1].split()[0]=='Z':break
  time.sleep(10)
