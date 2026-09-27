"""Replay the prepared isolated control/timing config; uses existing node caches."""
import json,os,subprocess
from pathlib import Path
base=Path('/tmp/dflash-boundary-replay')
manifest=json.loads((base/'manifest.json').read_text())
env=dict(os.environ,**manifest['runtime_environment'])
# Metadata remains real: hardware mocks only tensor streams.
with (base/'driver.log').open('w') as log:
 subprocess.run([manifest['runtime_binary'],'fabric',str(base/'runtime-config.json')],
                cwd=base,env=env,stdout=log,stderr=subprocess.STDOUT,check=True)
