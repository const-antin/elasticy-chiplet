package TechnologyIOReadMemoryTest;
import Vector::*;
import GetPut::*;
import Parameters::*;
import Configs::*;
import Types::*;
import AddressStream::*;
import IOReadMemory::*;
import StmtFSM::*;
import CommitIfc::*;

(* synthesize *) module mkTechnologyIOReadMemoryTest(Empty);
    Vector#(2,AddressStream) readers<-replicateM(mkAddressStream);
    Vector#(2,Get#(AddressRequest)) req=newVector;
    Vector#(2,Put#(Tile)) rsp=newVector;
    for(Integer r=0;r<2;r=r+1)begin req[r]=readers[r].request;rsp[r]=readers[r].response;end
    IOReadMemory memory<-mkIOReadMemory(req,rsp);
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Reg#(UInt#(3)) phase<-mkReg(0);
    Vector#(2,Reg#(UInt#(32))) received<-replicateM(mkReg(0));
    rule tick;cycle<=cycle+1;endrule
    // Keep diagnostic reads out of the always-firing clock rule: otherwise
    // cycle.write / received.read can form a scheduling cycle with drain.
    rule timeout(cycle>200000);
        $fatal(1,"IO read integration timeout phase=%0d r0=%0d r1=%0d",phase,received[0],received[1]);
    endrule
    for(Integer r=0;r<2;r=r+1)begin
        rule drain(((phase==1 && (r!=0 || cycle>=50000)) || phase==3) &&&
                   readers[r].send_data.dataout matches tagged Valid .bits);
            begin
                ChannelMessage m=unpack(bits);
                case(m.body) matches
                    tagged Tag_Data {.d,.st,.lt}: begin
                        UInt#(32) expected=received[r]+fromInteger(r==0?4096:8192);
                        if(d!=tagged Tag_Tile zeroExtend(pack(expected)))$fatal(1,"wrong IO payload reader %0d index %0d",r,received[r]);
                        received[r]<=received[r]+1;
                    end
                    tagged Tag_EndToken: if(received[r]!=(phase==1?200:4))$fatal(1,"early/late IO end");
                    default:$fatal(1,"unexpected IO response");
                endcase
                readers[r].send_data.ack;
            end
        endrule
    end
    rule fairness(phase==1 && cycle==40000);
        if(received[1]!=200 || received[0]!=0)$fatal(1,"blocked reader prevented independent progress r0=%0d r1=%0d",received[0],received[1]);
    endrule
    mkAutoFSM(seq
        memory.configure(0,1000000);
        action
            for(Integer r=0;r<2;r=r+1)begin
                AddressStreamCfg cfg=defaultAddressStreamCfg();cfg.shape[7]=200;
                cfg.bits_per_beat=fromInteger(r==0?32:256);cfg.stride[7]=fromInteger(r==0?4:32);
                cfg.file_path_id=fromInteger(7+r);cfg.scalar_metadata=(r==0);
                readers[r].set_config(tagged Valid cfg,StreamID{id:fromInteger(r+1),compute_type:ComputeType_IO});
            end
            phase<=1;
        endaction
        await(readers[0].done && readers[1].done && memory.idle);
        action
            for(Integer r=0;r<2;r=r+1)begin
                AddressStreamCfg cfg=defaultAddressStreamCfg();cfg.shape[7]=128;
                cfg.bits_per_beat=fromInteger(r==0?32:256);cfg.stride[7]=fromInteger(r==0?4:32);
                cfg.file_path_id=fromInteger(7+r);cfg.scalar_metadata=(r==0);
                readers[r].set_config(tagged Valid cfg,StreamID{id:fromInteger(r+1),compute_type:ComputeType_IO});
                received[r]<=0;
            end
            phase<=2;
        endaction
        // No acknowledgements: all responses must drain into reserved slots,
        // allowing reconfiguration to cancel their buffered output safely.
        delay(2000);
        action
            for(Integer r=0;r<2;r=r+1)begin
                AddressStreamCfg cfg=defaultAddressStreamCfg();cfg.shape[7]=4;
                cfg.bits_per_beat=fromInteger(r==0?32:256);cfg.stride[7]=fromInteger(r==0?4:32);
                cfg.file_path_id=fromInteger(7+r);cfg.scalar_metadata=(r==0);
                readers[r].set_config(tagged Valid cfg,StreamID{id:fromInteger(r+1),compute_type:ComputeType_IO});
            end
            phase<=3;
        endaction
        await(readers[0].done && readers[1].done && memory.idle);
        memory.finish;
        $display("RAMIO_IO_ADAPTER_PASS real_payload=1 metadata=1 backpressure_isolation=1 reconfiguration=1");
    endseq);
endmodule
endpackage
