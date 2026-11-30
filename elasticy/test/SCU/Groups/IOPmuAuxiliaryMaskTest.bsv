import Reconfigurable_IO_3META_PMU::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;

(* synthesize *)
module mkIOPmuAuxiliaryMaskTest(Empty);
 rule check;
  AddressStreamCfg read=defaultAddressStreamCfg();read.direction=tagged Read{output_idx:1};
  BufferizeConfig buffer_cfg=unpack(0);buffer_cfg.data_input_idx=1;buffer_cfg.data_output_idx=1;
  buffer_cfg.passthrough=True;buffer_cfg.token_input_idx=tagged Invalid;buffer_cfg.token_output_idx=tagged Invalid;
  TargetLoc target=TargetLoc{gpid:GlobalPortID{sid:StreamID{id:0,compute_type:ComputeType_PMU},pid:0},location:Location{x:2,y:0}};
  ReconfigurableIO_3META_PMU_Config c=ReconfigurableIO_3META_PMU_Config{
   io1:tagged Valid tagged Tag_AddressStream read,pmu1:tagged Valid tagged Tag_Bufferize buffer_cfg,
   mu1:tagged Invalid,mu2:tagged Invalid,mu3:tagged Invalid,
   id:StreamID{id:0,compute_type:ComputeType_IO},ready:True,targets:replicate(tagged Invalid),
   placement:tagged Valid Location{x:1,y:0},order_index:0};
  c.targets[1]=tagged Valid target;
  if(ioAuxiliaryInputs(c)!=0)$fatal(1,"Self-only read incorrectly requires an external stream");
  c.targets[0]=tagged Valid target;
  if(ioAuxiliaryInputs(c)!=1)$fatal(1,"plain passthrough auxiliary stream missing");
  c.targets[0]=tagged Invalid;c.targets[3]=tagged Valid target;
  c.mu1=tagged Valid tagged Tag_Flatten FlattenConfig{input_idx:0,output_idx:2,rank:1};
  c.mu2=tagged Valid tagged Tag_Promote PromoteConfig{input_idx:2,output_idx:3,rank:1};
  if(ioAuxiliaryInputs(c)!=1)$fatal(1,"remapped auxiliary stream missing");
  read.start=tagged IndexedPulse{input_idx:2,scale:512,trigger_rank:0};
  c.io1=tagged Valid tagged Tag_AddressStream read;
  if(ioAuxiliaryInputs(c)!=1)$fatal(1,"trigger confused with generated intermediate lane");
  c.mu1=tagged Invalid;c.mu2=tagged Invalid;c.targets[3]=tagged Invalid;
  if(ioAuxiliaryInputs(c)!=0)$fatal(1,"IndexedPulse trigger must be owned by loader");
  read.start=tagged Self;c.io1=tagged Valid tagged Tag_AddressStream read;
  buffer_cfg.passthrough=False;buffer_cfg.token_input_idx=tagged Valid 0;buffer_cfg.token_output_idx=tagged Valid 2;
  c.pmu1=tagged Valid tagged Tag_Bufferize buffer_cfg;c.targets[2]=tagged Valid target;
  if(ioAuxiliaryInputs(c)!=1)$fatal(1,"linked PMU reference input missing");
  buffer_cfg.token_input_idx=tagged Invalid;buffer_cfg.token_output_idx=tagged Invalid;
  c.pmu1=tagged Valid tagged Tag_Bufferize buffer_cfg;c.targets[2]=tagged Invalid;
  c.mu1=tagged Valid tagged Tag_Flatten FlattenConfig{input_idx:1,output_idx:0,rank:1};
  c.targets[1]=tagged Invalid;c.targets[0]=tagged Valid target;
  if(ioAuxiliaryInputs(c)!=0)$fatal(1,"local read transformed by meta must not wait for external End");
  $display("PASS IO_PMU_AUXILIARY_MASK self passthrough remap indexed reference internal");$finish(0);
 endrule
endmodule
