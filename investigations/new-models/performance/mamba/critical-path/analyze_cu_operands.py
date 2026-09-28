import re,json,collections,argparse,hashlib
from pathlib import Path
parser=argparse.ArgumentParser(description='Count actual CU operand/output FIFO occupancy in the frozen Mamba trace; no fire-count inference.')
parser.add_argument('trace_dir',type=Path)
parser.add_argument('--output',type=Path,required=True)
args=parser.parse_args()
R=args.trace_dir
hashes={}
# lane,chip,unit,name,stage,operand physical ports,output physical port,expected opcode
specs=[(0,5,'compute_units_0','mul',0,(0,1),0,2),(0,5,'compute_units_0','add',1,(0,2),0,0),(1,9,'compute_units_0','mul',0,(0,1),0,2),(1,9,'compute_units_0','add',1,(0,2),0,0),(2,2,'compute_units_0','mul',1,(2,0),0,2),(2,10,'pmu_units_1','add',4,(1,2),1,0),(3,14,'compute_units_0','mul',0,(0,1),0,2),(3,14,'compute_units_0','add',1,(0,2),0,0)]
def value(s):return int(s.split("'h")[1],16)
res=[]
for lane,chip,unit,op,stage,ports,out,opc in specs:
 trace=R/f'refined-chip-{chip}.tsv'
 hashes[trace.name]=hashlib.sha256(trace.read_bytes()).hexdigest()
 L=trace.read_text().splitlines()
 if len(L)<2:continue
 N=[a or b for a,b in re.findall(r'\{([^}]+)\}|(\S+)',L[0][8:])];S=L[1].split('\t')[1].split();t=int(L[1].split('\t')[0]);hist=collections.Counter();ready=[];starts=[]
 cu=1 if unit.startswith('pmu') else stage+1
 ix=[N.index(f'{unit}.internal_fifos_{stage}_{p}_rv') for p in ports]+[N.index(f'{unit}.internal_fifos_{stage+1}_{out}_rv')]
 cfg=N.index(f'{unit}.cu{cu}_binarymap_configured');oc=N.index(f'{unit}.cu{cu}_binarymap_opc')
 for row in L[2:]:
  if '\t' not in row:continue
  ts,ch=row.split('\t');ts=int(ts)
  lo=max(t,83500);hi=min(ts,100000)
  if hi>lo and value(S[cfg])==2 and value(S[oc])==opc:
   if not starts:starts=[lo//10]
   mask=tuple(value(S[i])>>296 for i in ix);hist[str(mask)]+=(hi-lo)//10
  changes=ch.split()
  for i,v in zip(changes[::2],changes[1::2]):S[int(i)]=v
  t=ts
 if t<100000:raise RuntimeError(f'{trace} ends before cycle10000')
 masks={tuple(map(int,k.strip('()').split(','))):v for k,v in hist.items()}
 res.append(dict(lane=lane,chip=chip,unit=unit,op=op,window=[8350,10000],sample_through=t//10,operand_physical_ports=list(ports),internal_input_stage=stage,internal_output_stage=stage+1,output_physical_port=out,configured_cycles=sum(hist.values()),operand0_absent_cycles=sum(v for k,v in masks.items() if not k[0]),operand1_absent_cycles=sum(v for k,v in masks.items() if not k[1]),both_operands_present_cycles=sum(v for k,v in masks.items() if k[0] and k[1]),both_operands_present_output_occupied_cycles=masks.get((1,1,1),0),occupancy_cycles=dict(hist)))
report=dict(window_cycles=[8350,10000],fifo_valid_bit=296,trace_sha256=hashes,limitations=['Operand absence is an actual inability to execute; absence counts overlap and are not additive attribution.', 'Output occupied does not prove a blocked cycle because PipelineFIFOF can dequeue and enqueue in the same cycle.', 'Configuration/opcode filter excludes reconfigured suffix; 0-width PulseWire signals are not used.', 'Trace counts FIFO state, not ALU fire or committed output transactions.'],operators=res)
args.output.write_text(json.dumps(report,indent=2)+'\n')
print(args.output)
