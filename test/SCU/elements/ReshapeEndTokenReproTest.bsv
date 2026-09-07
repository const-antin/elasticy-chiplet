import ReconfigurableMetaUnit::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import TestBase::*;
import Configs::*;

// Reproduces (or refutes) the "missing end token from Reshape's output"
// report: mu3 configured as
//   Tag_Reshape ReshapeConfig { input_idx: 0, output_idx: 0, chunk_size: 1,
//                                split_dim: 0, pad_value: Invalid }
// This drives mkReconfigurableMetaUnit directly (bypassing the
// Reconfigurable_IO_3META wrapper entirely) to isolate whether the bug is
// inside the meta-unit itself or in the wrapper's routing around it.
module mkReshapeEndTokenReproTest (Test);
    let inputs <- replicateM(mkPipelineFIFOF());
    let outputs <- replicateM(mkPipelineFIFOF());
    Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);

    GlobalPortID msg_id = GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0};

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs,
        outputs,
        test_my_id,
        0
    );

    mkAutoFSM(
        seq
            action
                meta_unit.set_new_config(
                    tagged Valid tagged Tag_Reshape ReshapeConfig {
                        input_idx: 0,
                        output_idx: 0,
                        pad_stream: 0,
                        split_dim: 0,
                        chunk_size: 1,
                        pad_value: tagged Invalid
                    },
                    StreamID{ id: 0, compute_type: ComputeType_MU }
                );
                $display("[REPRO] configured reshape chunk_size=1 split_dim=0");
            endaction
            repeat (2) noAction;
            action
                inputs[0].enq(pack(ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile 42, 0, 0),
                    id: msg_id
                }));
                $display("[REPRO] enqueued data tile");
            endaction
            repeat (3)
                action
                    if (outputs[0].notEmpty) begin
                        ChannelMessage data_out_cm = unpack(outputs[0].first);
                        $display("[REPRO] data output: ", fshow(data_out_cm));
                        outputs[0].deq;
                    end
                endaction
            action
                inputs[0].enq(pack(ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: msg_id
                }));
                $display("[REPRO] enqueued Tag_EndToken");
            endaction
            repeat (6)
                action
                    if (outputs[0].notEmpty) begin
                        ChannelMessage out_cm = unpack(outputs[0].first);
                        $display("[REPRO] post-end output: ", fshow(out_cm));
                        if (out_cm.body matches tagged Tag_EndToken) begin
                            $display("[REPRO] SUCCESS: saw Tag_EndToken on outputs[0]");
                            test_success();
                        end
                        outputs[0].deq;
                    end
                    $display("[REPRO] all_outputs_end_token_dequeued=", fshow(meta_unit.all_outputs_end_token_dequeued()));
                endaction
            action
                $display("[REPRO] FAILURE: never saw Tag_EndToken on outputs[0] within the wait window");
                test_failure();
            endaction
        endseq
    );
endmodule
