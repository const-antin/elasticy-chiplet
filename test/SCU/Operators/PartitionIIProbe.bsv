import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import ConfigReg::*;
import TestBase::*;

`include "src/SCU/Operators/Partition.bsv"

// Throughput probe (not a correctness test): input and selector sources are
// always-ready (driven combinationally every cycle from a free-running
// counter, never empty), and every output port acks the instant it has valid
// data (never blocking). Observes whether mkPartition sustains II=1 under
// these ideal conditions.
module mkPartitionIIProbe (Test);
    Bit#(4) stage_position = 0;
    let partition <- mkPartition(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    Reg#(UInt#(32)) src_ctr <- mkReg(0);

    rule feed_input;
        partition.recv_inputs.datain(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(src_ctr)), 0, 0),
            id: default_id
        }));
    endrule
    rule feed_selector;
        // Bit 0 set only -> routes to local output 0 exclusively (output_idx
        // below activates local outputs 0..3, but only bit 0 is ever set here).
        partition.recv_selector.datain(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 1, 0, 0),
            id: default_id
        }));
    endrule
    rule advance_src if (partition.recv_inputs.accept());
        src_ctr <= src_ctr + 1;
    endrule

    for (Integer i = 0; i < valueOf(PARTITION_NUM_OUTPUTS); i = i + 1) begin
        rule drain_output if (partition.send_outputs[i].dataout() matches tagged Valid .msg);
            partition.send_outputs[i].ack();
        endrule
    end

    Reg#(UInt#(32)) cyc <- mkReg(0);
    rule tick;
        cyc <= cyc + 1;
        if (partition.send_outputs[0].dataout() matches tagged Valid .m) begin
            $display("cyc=%0d OUT[0] valid", cyc);
        end else begin
            $display("cyc=%0d ----", cyc);
        end
    endrule

    mkAutoFSM(seq
        action
            let x <- partition.set_new_config(tagged Valid tagged Tag_Partition PartitionConfig {
                min_sel_idx: 0,
                output_idx: cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Valid 2, cons(tagged Valid 3, nil)))),
                hold_rank: 0
            });
        endaction
        delay(30);
        action
            test_success();
        endaction
    endseq);
endmodule
