#!/usr/bin/env python3
"""Guard the MU's explicit no-payload-storage architectural boundary.

This checks source structure, not synthesized area or timing. The physical
FIFO shell is intentionally outside the storage-free core.
"""
import re
from pathlib import Path

root = Path(__file__).resolve().parent.parent
scu = root / 'src/SCU'

def code(path):
    text = path.read_text()
    text = re.sub(r'/\*.*?\*/', '', text, flags=re.S)
    return re.sub(r'//[^\n]*', '', text)

for name in ['MetaInstructions', 'MetaControlTypes', 'MetaControl', 'MetaComplexControl']:
    text = code(scu / (name + '.bsv'))
    imports = re.findall(r'import\s+(\w+)::', text)
    allowed = {'Parameters', 'Vector', 'MetaInstructions', 'MetaControlTypes', 'MetaComplexControl'}
    assert set(imports) <= allowed, (name, imports)
    assert not re.search(r'\b(Tile|Data|ChannelMessage|ChannelMessageBits|Reg|FIFO|FIFOF|RegFile)\b', text), name

core = code(scu / 'Operators/UnifiedMeta.bsv')
register_types = re.findall(r'Reg#\((.*?)\)\s+\w+\s*<-', core)
assert sorted(register_types) == sorted(['MetaInstruction', 'MetaState', 'Bool', 'Bool', 'Bit#(NUM_PORTS)']), register_types
constructors = set(re.findall(r'\b(mk\w+)\s*\(', core)) | set(re.findall(r'<-\s*(mk\w+)\s*;', core))
assert constructors <= {'mkUnifiedMeta', 'mkReg', 'mkDWire', 'mkPulseWireOR', 'mkRecv', 'mkSend'}, constructors
wrapper = code(scu / 'elements/ReconfigurableMetaUnit.bsv')
assert len(re.findall(r'<-\s*mkUnifiedMeta\(', wrapper)) == 1
assert not re.search(r'<-\s*mk(Broadcast|Counter|ExpandRef|Flatten|Partition|Promote|Reassemble|Repeat\w*|Reshape|Rotate|Select|Filter\w*|TakeLast|Parallel\w*|Deparallelize|EagerMerge)\(', wrapper)
print('PASS shared MU structural storage boundary: narrow control only, one core')
