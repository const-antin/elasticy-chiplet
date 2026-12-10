package IOUnitMemoryTest;
import AddressStream::*;
import ReconfigurableIOUnit::*;
import IOReadMemory::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import GetPut::*;
(* synthesize *) module mkIOUnitMemoryTest(Empty);
    Vector#(NUM_INPUTS,FIFOF#(ChannelMessageBits)) ins<-replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS,FIFOF#(ChannelMessageBits)) outs<-replicateM(mkFIFOF);
    StreamID sid=StreamID{id:1,compute_type:ComputeType_IO};
    Reg#(Maybe#(GlobalPortID)) id<-mkReg(tagged Valid GlobalPortID{sid:sid,pid:0});
    let unit<-mkReconfigurableIOUnit(ins,outs,id,0);
    Vector#(1,Get#(AddressRequest)) requests=replicate(unit.request);
    Vector#(1,Put#(Tile)) responses=replicate(unit.response);
    IOReadMemory memory<-mkIOReadMemory(requests,responses);
    Reg#(Bool) started<-mkReg(False);
    Reg#(Bool) ended<-mkReg(False);
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Reg#(UInt#(32)) received<-mkReg(0);
    rule tick;
        cycle<=cycle+1;if(cycle>10000)$fatal(1,"IO wrapper timeout");
    endrule
    rule configure(!started);
        AddressStreamCfg c=defaultAddressStreamCfg();
        c.shape[7]=200;c.stride[7]=4;c.bits_per_beat=32;c.file_path_id=7;c.scalar_metadata=True;
        unit.set_new_config(tagged Valid (tagged Tag_AddressStream c),sid);
        memory.configure(0,1000000);started<=True;
    endrule
    // Deliberately grant no idealized read credits: Ramulator is the only read
    // bandwidth authority. Legacy credit state must not throttle this path.
    rule checkCredits(started);
        if(unit.offchip_read_credit_wanted)$fatal(1,"Ramulator read requested ideal credits");
    endrule
    rule drain(started && cycle>1000);
        ChannelMessage m=unpack(outs[0].first);outs[0].deq;
        case(m.body) matches
            tagged Tag_Data {.d,.st,.lt}:begin
                if(d!=tagged Tag_Tile zeroExtend(pack(received+4096)))$fatal(1,"IO wrapper payload/order");
                received<=received+1;
            end
            tagged Tag_EndToken:begin
                if(received!=200)$fatal(1,"IO wrapper count");ended<=True;
            end
            default:$fatal(1,"IO wrapper response type");
        endcase
    endrule
    rule finish(ended && memory.idle && unit.all_outputs_end_token_dequeued);
        memory.finish;
        $display("RAMIO_IO_WRAPPER_PASS no_ideal_credits=1 real_metadata=1 outputs=200");$finish;
    endrule
endmodule
endpackage
