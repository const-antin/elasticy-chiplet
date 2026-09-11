import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import ReconfigurableIOUnit::*;
import Partition::*;

(* synthesize *)
module mkStreamEndIsolationTest(Empty);
    let writer <- mkAW_Random(0);
    let partition <- mkPartition(0);
    Reg#(UInt#(8)) cycle <- mkReg(0);
    Reg#(Bool) data_acked <- mkReg(False);
    Reg#(Bool) addr_acked <- mkReg(False);
    Reg#(Bool) partition_end <- mkReg(False);
    let ending = pack(ChannelMessage { body: tagged Tag_EndToken,
        id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0} });

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 100) $fatal(1, "Stream end isolation timed out");
    endrule
    rule configure (cycle == 0);
        writer.set_new_config(tagged Valid tagged Tag_AW_Random AW_RandCfg {
            input_data_idx: 0, input_addr_idx: 1, tensor_shape: replicate(0),
            base_addr: 0, file_path_id: 0, scale_row: 1, scale_col: 1 });
        Vector#(NUM_PORTS, Maybe#(PortID)) outputs = replicate(tagged Invalid);
        outputs[0] = tagged Valid 0;
        partition.set_new_config(tagged Valid tagged Tag_Partition PartitionConfig {
            input_idx: 0, sel_idx: 1, output_idx: outputs, min_sel_idx: 0, hold_rank: 0 });
    endrule
    // The first input disappears before the second ends. Neither writer
    // end rule may depend implicitly on the other input wire being driven.
    rule writer_data (cycle > 1 && !data_acked);
        writer.recv_data.datain(ending);
    endrule
    rule ack_data (writer.recv_data.accept());
        data_acked <= True;
    endrule
    rule writer_addr (cycle > 10 && !addr_acked);
        writer.recv_addr.datain(ending);
    endrule
    rule ack_addr (writer.recv_addr.accept());
        addr_acked <= True;
    endrule
    rule no_early_done (cycle > 2 && cycle < 10);
        if (writer.all_outputs_end_token_dequeued()) $fatal(1, "Writer finished before address end");
    endrule
    // Present both ends concurrently: independent latches must both update.
    rule partition_inputs (cycle > 1 && !partition_end);
        partition.recv_inputs.datain(ending);
        partition.recv_selector.datain(ending);
    endrule
    rule partition_output (cycle > 5 && !partition_end);
        if (partition.send_outputs[0].dataout() matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (!(msg.body matches tagged Tag_EndToken ? True : False)) $fatal(1, "Expected partition end");
            partition.send_outputs[0].ack();
            partition_end <= True;
        end
    endrule
    rule finish (cycle > 20 && data_acked && addr_acked && partition_end);
        if (!writer.all_outputs_end_token_dequeued() || !partition.all_outputs_end_token_dequeued())
            $fatal(1, "End acknowledgment did not complete");
        $display("PASS: skewed writer ends and concurrent partition ends");
        $finish(0);
    endrule
endmodule
