#!/usr/bin/env python3
"""Compatibility and delayed-End regressions for the shared IO PMU."""
import json,re
from run_io_pmu_shared_storage import E,BUILD,build,run
CASES=[('IOPmuSharedInputCloseTest','SCU/Groups/'),('IOPmuInputCloseTest','SCU/Groups/'),
       ('IOPmuGroupMemoryTest','SCU/Groups/'),('PMUInputCompletionTest','')]
def main():
    results={}
    for name,folder in CASES:
        build('mk'+name,f'test/{folder}{name}.bsv')
        text=run('mk'+name,name)
        results[name]=dict(passed=True,summary=re.findall(r'(?m)^PASS.*$',text))
    (E/BUILD/'regressions.json').write_text(json.dumps(results,indent=2)+'\n')
    print(json.dumps(results,indent=2))
if __name__=='__main__':main()
