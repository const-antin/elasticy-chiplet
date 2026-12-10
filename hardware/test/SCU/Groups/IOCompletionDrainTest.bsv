import Reconfigurable_IO_3META::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import StmtFSM::*;
import HandshakeTypes::*;
import CommitIfc::*;
import InterconnectTypes::*;

// External memory response completes, but the downstream consumer deliberately
// withholds its handshake. Operator-local End acknowledgement cannot retire
// this configuration while its data/End remain in the group pipeline.
(* synthesize *)
module mkIOCompletionDrainTest(Empty);
    let dut <- mkReconfigurableIO_3META(Location {x:1,y:0});
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule tick;
        cycles <= cycles+1;
        if(cycles==500) $fatal(1,"drain regression timeout");
    endrule
    rule grants;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
    endrule
    AddressStreamCfg c=defaultAddressStreamCfg();
    c.direction=tagged Read {output_idx:1}; c.shape[7]=1; c.bits_per_beat=256;
    Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets=replicate(tagged Invalid);
    targets[0]=tagged Valid TargetLoc {gpid:GlobalPortID {sid:StreamID {id:0,compute_type:ComputeType_PMU},pid:0},location:Location {x:2,y:1}};
    ReconfigurableIO_3META_Config cfg=ReconfigurableIO_3META_Config {
        io1:tagged Valid tagged Tag_AddressStream c,
        mu1:tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {input_idx:1,output_idx:0,num_repeats:1},
        mu2:tagged Invalid,mu3:tagged Invalid,
        id:StreamID {id:0,compute_type:ComputeType_IO},ready:True,targets:targets,
        placement:tagged Valid Location {x:1,y:0},order_index:0};
    mkAutoFSM(seq
        dut.write_config(cfg,True);
        dut.start;
        action let req <- dut.memory_requests.get; endaction
        dut.memory_responses.put(42);
        delay(80);
        action if(dut.is_finished) $fatal(1,"configuration retired before output drain"); endaction
        $display("PASS IO retains configuration under output backpressure");
        $finish(0);
    endseq);
endmodule
