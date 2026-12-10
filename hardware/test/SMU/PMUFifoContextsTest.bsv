import SynthBSV_PMU::*;
import CommitIfc::*;
import MemoryBackendIfc::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
(* synthesize *)
module mkPMUFifoContextsTest(Empty);
    let dut<-mkSynthBSV_PMU(0,0,0,4);
    Reg#(UInt#(32)) cycle<-mkReg(0);
    Reg#(UInt#(3)) producer<-mkReg(0);
    Reg#(UInt#(3)) consumer<-mkReg(0);
    Reg#(UInt#(32)) reserved<-mkReg(0);
    Reg#(UInt#(32)) sent<-mkReg(0);
    Reg#(UInt#(32)) received<-mkReg(0);
    Reg#(Bool) inputConfigured<-mkReg(False);
    Reg#(Bool) outputConfigured<-mkReg(False);
    Reg#(Bool) initialized<-mkReg(False);
    Reg#(Bool) checked<-mkReg(False);
    Reg#(Bool) stalls<-mkReg(False);
    FIFOF#(UInt#(32)) arrivals<-mkSizedFIFOF(128);
    function UInt#(32) count(UInt#(3) k);return k==0 ? 1024 : (k==1 ? 2048 : (k==2 ? 0 : 17));endfunction
    function GlobalPortID owner(UInt#(3) k);return GlobalPortID{sid:StreamID{id:zeroExtend(k),compute_type:ComputeType_IO},pid:0};endfunction
    function Tile pattern(UInt#(3) k,UInt#(32) i);
        Vector#(TDiv#(SizeOf#(Tile),64), Bit#(64)) words=newVector;
        for(Integer j=0;j<valueOf(TDiv#(SizeOf#(Tile),64));j=j+1)
            words[j]=(zeroExtend(pack(k))<<56)^(zeroExtend(pack(i))<<16)^fromInteger(j*733+19);
        return pack(words);
    endfunction
    rule tick;cycle<=cycle+1;if(cycle==20000) $fatal(1,"FIFO contexts timeout");endrule
    rule init(!initialized);dut.fifo_context.enable_reservations;initialized<=True;let s<-$test$plusargs("output-stalls");stalls<=s;endrule
    rule credits;
        dut.offchip_read_credit_grant(False);dut.offchip_write_credit_grant(False);
        dut.fifo_context.reservation_demand(producer<4);
    endrule
    rule input_config(initialized && producer<4 && !inputConfigured);
        dut.fifo_context.configure_input(owner(producer));inputConfigured<=True;
    endrule
    rule issue(inputConfigured && reserved<count(producer));
        dut.fifo_context.reserve;arrivals.enq(cycle+80);reserved<=reserved+1;
    endrule
    rule offer(inputConfigured && (dut.fifo_context.input_owner==tagged Valid owner(producer).sid) && sent<count(producer) && arrivals.first<=cycle);
        dut.data_in.datain(pack(ChannelMessage{id:owner(producer),body:tagged Tag_Data tuple3(tagged Tag_Tile pattern(producer,sent),truncate(sent),0)}));
    endrule
    rule accept(inputConfigured && sent<count(producer) && arrivals.first<=cycle && dut.data_in.accept);
        arrivals.deq;sent<=sent+1;
        $display("FIFO_STORE cycle=%0d context=%0d index=%0d",cycle,producer,sent);
    endrule
    rule offer_end(inputConfigured && (dut.fifo_context.input_owner==tagged Valid owner(producer).sid) && sent==count(producer));dut.data_in.datain(pack(ChannelMessage{id:owner(producer),body:tagged Tag_EndToken}));endrule
    rule accept_end(inputConfigured && sent==count(producer) && dut.data_in.accept);
        producer<=producer+1;sent<=0;reserved<=0;inputConfigured<=False;
    endrule
    rule output_config(cycle>=2000 && consumer<4 && !outputConfigured);
        dut.fifo_context.configure_output(owner(consumer),False);outputConfigured<=True;
    endrule
    rule output_data(outputConfigured && (!stalls || cycle%17>=3) &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage m=unpack(raw);dut.data_out.ack;
        if(m.id!=owner(consumer)) $fatal(1,"FIFO output context mismatch");
        case(m.body) matches
            tagged Tag_Data {.d,.st,.lt}: begin
                if(d!=tagged Tag_Tile pattern(consumer,received) || st!=truncate(received) || lt!=0 || received>=count(consumer)) $fatal(1,"FIFO payload mismatch");
                $display("FIFO_OUT cycle=%0d context=%0d index=%0d",cycle,consumer,received);received<=received+1;
            end
            tagged Tag_EndToken: begin
                if(received!=count(consumer)) $fatal(1,"FIFO early End");
                received<=0;consumer<=consumer+1;outputConfigured<=False;
            end
            default:$fatal(1,"FIFO bad output");
        endcase
    endrule
    rule capacity_check;
        if(dut.fifo_context.occupied_and_reserved>1024) $fatal(1,"FIFO capacity overflow");
    endrule
    rule full_check(cycle==1900);
        if(dut.fifo_context.occupied_and_reserved!=1024 || producer!=1 || reserved!=0 || sent!=0) $fatal(1,"FIFO full reservation failed");
        checked<=True;$display("FIFO_FULL capacity=1024 successor_reserved=0");
    endrule
    rule finish(consumer==4);
        if(!checked || producer!=4 || dut.fifo_context.occupied_and_reserved!=0) $fatal(1,"FIFO completion mismatch");
        $display("PASS FIFO_CONTEXTS normal_data_ports=1 frames=1024 tiles=3089 ends=4");$finish(0);
    endrule
endmodule
