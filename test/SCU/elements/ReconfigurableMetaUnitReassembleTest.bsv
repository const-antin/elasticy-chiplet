import ReconfigurableMetaUnit::*;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import TestBase::*;
import Configs::*;
import GetPut::*;

`include "src/SCU/elements/ReconfigurableMetaUnit.bsv"

module mkReconfigurableMetaUnitSmokeTest (Test);
    let inputs <- replicateM(mkPipelineFIFOF());
    let outputs <- replicateM(mkPipelineFIFOF());
    Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs, 
        outputs, 
        test_my_id,
        0
    );

    Reg#(Bool) received_output <- mkReg(False);

    rule display_output;
        Bool received_any_output = False;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            
            if (outputs[i].notEmpty) begin
                $display("Output %d: %s", i, fshow(outputs[i].first));
                outputs[i].deq;
                received_any_output = True;
            end
        end
        if (received_any_output) begin
            received_output <= True;
        end
    endrule 

    mkAutoFSM(
        seq 
            action 
                Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_idx = replicate(tagged Invalid);
                input_idx[0] = tagged Valid 1;
                input_idx[1] = tagged Valid 2;
                let x <- meta_unit.set_new_config(
                    tagged Valid 
                    tagged Tag_Reassemble 
                    ReassembleConfig {
                        input_idx: input_idx, 
                        sel_fifo_idx: fromInteger(0), 
                        output_idx: fromInteger(0), 
                        num_inputs: fromInteger(2), 
                        idx_lo: fromInteger(0), 
                        idx_hi: fromInteger(2)}, StreamID{ id: 0, compute_type: ComputeType_MU });

                test_my_id <= tagged Valid GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0};
                `DEBUG_RECONFIGURABLEMETAUNIT_DISPLAY(("Set config: ", fshow(x)));
            endaction 
            action 
                meta_unit.set_default_config();
                $display("Set default config");
            endaction 
            action 
                inputs[0].enq(
                    ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile 1, 0, 0, 0), 
                        id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0},
                        ctr: 0
                    }
                );
                inputs[1].enq(
                    ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile 1, 0, 0, 0), 
                        id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 1},
                        ctr: 0
                    }
                );
                inputs[2].enq(
                    ChannelMessage {
                        body: tagged Tag_Inner tuple4(tagged Tag_Tile 1, 0, 0, 0), 
                        id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 2},
                        ctr: 0
                    }
                );
                $display("Enqueued input 1");
            endaction 
            await(received_output);
            test_success();
        endseq 
    );
endmodule