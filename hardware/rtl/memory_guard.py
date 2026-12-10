"""Run one compiler process group with a measured physical-memory ceiling."""
import ctypes
import errno
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time


class DarwinUsage(ctypes.Structure):
    # SDK sys/resource.h rusage_info_v2, including compressed physical footprint.
    _fields_ = [('uuid',ctypes.c_uint8*16)] + [(name,ctypes.c_uint64) for name in [
        'user_time','system_time','pkg_idle_wkups','interrupt_wkups','pageins',
        'wired_size','resident_size','phys_footprint','proc_start_abstime',
        'proc_exit_abstime','child_user_time','child_system_time',
        'child_pkg_idle_wkups','child_interrupt_wkups','child_pageins',
        'child_elapsed_abstime','diskio_bytesread','diskio_byteswritten']]


def process_memory(pid):
    if sys.platform == 'darwin':
        library = ctypes.CDLL('/usr/lib/libproc.dylib',use_errno=True)
        usage = DarwinUsage()
        if library.proc_pid_rusage(pid,2,ctypes.byref(usage)) != 0:
            code=ctypes.get_errno()
            if code==errno.ESRCH: return 0,[]
            raise OSError(code,f'cannot measure physical footprint of compiler process {pid}')
        capacity=library.proc_listchildpids(pid,None,0)
        if capacity<0: raise OSError(ctypes.get_errno(),'cannot enumerate compiler child processes')
        children=[]
        if capacity:
            # proc_listchildpids returns a PID count, unlike proc_listpids.
            buffer=(ctypes.c_int*(capacity+32))()
            written=library.proc_listchildpids(pid,buffer,ctypes.sizeof(buffer))
            if written<0: raise OSError(ctypes.get_errno(),'cannot enumerate compiler child processes')
            children=[int(buffer[i]) for i in range(written) if buffer[i]>0]
        return int(usage.phys_footprint),children
    if sys.platform.startswith('linux'):
        try:
            status=Path(f'/proc/{pid}/status').read_text()
            values={line.split(':',1)[0]:line.split(':',1)[1].strip() for line in status.splitlines() if ':' in line}
            size=sum(int(values.get(key,'0 kB').split()[0])*1024 for key in ['VmRSS','VmSwap'])
            children=[int(x) for x in Path(f'/proc/{pid}/task/{pid}/children').read_text().split()]
            return size,children
        except FileNotFoundError:
            return 0,[]
    raise RuntimeError(f'physical memory enforcement is unavailable on {sys.platform}')


def family_memory(pid):
    total=0
    pending=[pid]
    seen=set()
    while pending:
        current=pending.pop()
        if current in seen: continue
        seen.add(current)
        usage,children=process_memory(current)
        total+=usage
        pending.extend(children)
    return total


def run_bounded(command, *, cwd, environment, log, limit_bytes, timeout_seconds=None):
    log=Path(log)
    report_path=log.with_name(log.stem+'-memory.json')
    peak=0
    reason=None
    started=time.monotonic()
    with log.open('w') as output:
        process=subprocess.Popen(command,cwd=cwd,env=environment,stdout=output,
                                 stderr=subprocess.STDOUT,start_new_session=True)
        try:
            while process.poll() is None:
                peak=max(peak,family_memory(process.pid))
                if limit_bytes is not None and peak>limit_bytes:
                    reason=f'physical memory ceiling exceeded: {peak/(1<<30):.2f} GiB > {limit_bytes/(1<<30):.2f} GiB'
                if timeout_seconds is not None and time.monotonic()-started>timeout_seconds:
                    reason=f'static compilation timeout after {timeout_seconds} seconds'
                if reason:
                    os.killpg(process.pid,signal.SIGKILL)
                    process.wait()
                    break
                time.sleep(0.5)
        except BaseException as error:
            reason=f'memory watchdog could not enforce its limit: {error}'
            if process.poll() is None:
                os.killpg(process.pid,signal.SIGKILL)
                process.wait()
            if not isinstance(error,Exception): raise
            raise RuntimeError(f'{reason}; compiler stopped; see {report_path}') from error
        finally:
            report_path.write_text(json.dumps({'command':command,'pid':process.pid,
                'physical_limit_bytes':limit_bytes,'observed_peak_bytes':peak,
                'sampling_seconds':0.5,'exit_code':process.poll(),'stop_reason':reason,
                'measurement':'Darwin physical footprint including compressed memory' if sys.platform=='darwin' else 'Linux RSS plus swap'},indent=2)+'\n')
    if process.returncode and reason is None:
        try: os.killpg(process.pid,signal.SIGKILL)
        except ProcessLookupError: pass
    if reason:
        raise RuntimeError(f'{reason}; compiler stopped; see {report_path}')
    return process.returncode
