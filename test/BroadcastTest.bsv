import ReconfigurableMetaUnit::*;
import Parameters::*;
import Types::*;
import FIFOF::*;
import Vector::*;
import StmtFSM::*;
import Configs::*;
import SpecialFIFOs::*;

module mkBroadcastTest (Empty);

    // Create input/output FIFOs for Broadcast (BROADCAST_NUM_INPUTS inputs, BROADCAST_NUM_OUTPUTS outputs)
    Vector#(BROADCAST_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF());
    Vector#(BROADCAST_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkPipelineFIFOF());

    // Create registers needed by the Broadcast MU
    Reg#(SelectedMU) selected_mu <- mkReg(Broadcast_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID{
        sid: StreamID { id: 0, compute_type: ComputeType_MU },
        pid: 0
    });

    // Instantiate Broadcast directly
    let broadcast <- mkBroadcast(
        input_fifos,
        output_fifos,
        selected_mu,
        my_id,
        0  // stage_position
    );

    mkAutoFSM (
        par 
        seq 
            action 
                // Build the output_idx vector, mark first three outputs as targets
                Vector#(BROADCAST_NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) out_vec = replicate(tagged Invalid);
                out_vec[0] = tagged Valid 0;
                out_vec[1] = tagged Valid 1;
                out_vec[2] = tagged Valid 2;
                out_vec[3] = tagged Valid 3;

                // Create and send a BroadcastConfig wrapped in the MU config tag
                ReconfigurableMetaUnitConfig cfg = tagged Tag_Broadcast BroadcastConfig { input_idx: fromInteger(0), output_idx: out_vec };
                let _ <- broadcast.set_new_config(tagged Valid cfg);
                $display("Configured Broadcast");
            endaction 
            
            action
                // Send one data tile on input port 0
                ChannelMessage input_msg = ChannelMessage {
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile 0, 0, 0),
                    id: my_id.Valid,
                    ctr: 0
                };
                input_fifos[0].enq(input_msg);
                $display("Sent input tile to Broadcast input 0");
            endaction 
        endseq 

        // Wait for any of the broadcast outputs to become available
        seq
            while (!(output_fifos[0].notEmpty || output_fifos[1].notEmpty || output_fifos[2].notEmpty || output_fifos[3].notEmpty)) noAction;

            action
                // Read and display all outputs that are present
                if (output_fifos[0].notEmpty) begin
                    let r0 = output_fifos[0].first;
                    output_fifos[0].deq;
                    $display("Broadcast Out[0]: ", fshow(r0));
                end
                if (output_fifos[1].notEmpty) begin
                    let r1 = output_fifos[1].first;
                    output_fifos[1].deq;
                    $display("Broadcast Out[1]: ", fshow(r1));
                end
                if (output_fifos[2].notEmpty) begin
                    let r2 = output_fifos[2].first;
                    output_fifos[2].deq;
                    $display("Broadcast Out[2]: ", fshow(r2));
                end
                if (output_fifos[3].notEmpty) begin
                    let r3 = output_fifos[3].first;
                    output_fifos[3].deq;
                    $display("Broadcast Out[3]: ", fshow(r3));
                end
            endaction
        endseq
        endpar
    );
endmodule
