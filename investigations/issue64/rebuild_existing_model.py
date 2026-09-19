"""Incremental native rebuild: preserve mtimes when generated files are unchanged.

Used only for controlled experiments after collecting the original trace. This
runs the repository's builder unchanged, but avoids rewriting identical layout
text and unnecessarily invalidating every dependent BSV package.
"""
from pathlib import Path
import runpy
import sys
original_write=Path.write_text
def write_if_changed(self,data,*args,**kwargs):
    try:
        if self.read_text(encoding=kwargs.get('encoding')) == data:return len(data)
    except (OSError,UnicodeError):pass
    return original_write(self,data,*args,**kwargs)
Path.write_text=write_if_changed
builder=Path(sys.argv[1]).resolve()
sys.argv=sys.argv[1:]
runpy.run_path(str(builder),run_name='__main__')
