"""Correct logical-vs-physical writer counts without modifying run artifacts."""
from pathlib import Path
import copy,hashlib,json,math,re

def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def correct(contract,root,proof):
 assert sha(root/'llama_parallel.pb')==contract['source_pb_sha256']==proof['source_pb_sha256']
 assert sha(root/'PackedConfigs.bsv')==contract['packed_sha256']==proof['packed_sha256']
 packed=(root/'PackedConfigs.bsv').read_text();shapes={}
 for m in re.finditer(r'ReconfigurableIO_3META_PMU_Config config_(\d+) = .*?\n \};',packed,re.S):
  if 'direction: tagged Write' not in m[0]:continue
  fid=int(re.search(r'file_path_id: (\d+)',m[0])[1]);assert fid not in shapes
  dims=[int(x) for x in re.findall(r'Cons\((\d+),',re.search(r'shape: (.*?), stride:',m[0])[1])];assert len(dims)==8;shapes[fid]=dims
 rows={x['file_id']:x for x in proof['rows']};assert len(rows)==len(proof['rows'])==48
 assert set(rows)==set(shapes)=={x['file_id'] for x in contract['writers']}
 result=copy.deepcopy(contract)
 for w in result['writers']:
  row=rows[w['file_id']];assert row['hardware_tile']==[16,16]
  assert row['logical_tiles']==math.prod(row['logical_shape'])==w['expected_data_events']
  scale=[(n+15)//16 for n in row['logical_tile']];assert all(n>0 for n in row['logical_tile']) and scale==row['physical_scale']
  assert row['encoded_shape']==shapes[w['file_id']]
  physical=math.prod(x for x in row['encoded_shape'] if x)
  assert physical==row['logical_tiles']*math.prod(scale)==row['physical_tiles']
  w['expected_data_events']=physical
 assert sum(w['expected_data_events'] for w in result['writers'])==proof['total_physical_tiles']==384
 assert sum(w['expected_data_events'] for w in result['writers'] if w['final_output'])==proof['final_output_physical_tiles']==256
 return result
