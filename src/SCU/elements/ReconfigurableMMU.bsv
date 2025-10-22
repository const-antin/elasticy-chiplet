import Types::*;
import InputAdapter::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import FIFO::*;
import ReconfigurableMU::*;
import ReconfigurableCU::*;
import PreemptionTable::*;
import StmtFSM::*;

typedef 4 BINARYMAP_NUM_INPUTS;
typedef 4 BINARYMAP_NUM_OUTPUTS;

typedef Tuple2#(Maybe#(ReconfigurableMMUConfig), Maybe#(ReconfigurableMMUState)) ReconfigurableMMUSnapshot;
typedef BinaryMapState ReconfigurableMMUState;

typedef union tagged {
  BinaryMapConfig Tag_Matmul;
} ReconfigurableMMUConfig deriving (Bits, FShow);

// Definition of encompassing unit 
interface ReconfigurableMatmulUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableMMUState)) configure(ReconfigurableMMUSnapshot new_config);
endinterface 

module mkReconfigurableMMUUnit#(
    Vector#(BINARYMAP_NUM_INPUTS, GetS#(ChannelMessage)) inputs,
    Vector#(BINARYMAP_NUM_OUTPUTS, Put#(ChannelMessage)) outputs
) (ReconfigurableMatmulUnit_IFC);
    let binarymap_to_alu <- replicateM(mkWire);
    let binarymap_to_alu_op <- mkWire;
    let alu_result <- mkWire();

    rule binary_r;
        let x = binarymap_to_alu[0];
        let y = binarymap_to_alu[1];
        let z = binarymap_to_alu_op;
        alu_result <= x;
    endrule

    // TODO: Actually insert ALU logic
    let binarymap <- mkBinaryMap(binarymap_to_alu, binarymap_to_alu_op, alu_result, inputs, outputs);
    
    method ActionValue#(Maybe#(ReconfigurableMMUState)) configure(ReconfigurableMMUSnapshot new_config);
        Maybe#(ReconfigurableMMUState) state = tagged Invalid;
        // let c_to_store <- binarymap.allocate_raw(new_config);

        // let sid = 0;
        // if (tpl_1(new_config) matches tagged Valid .v) begin 
        //     $display("The StreamID is ", fshow(v));
        // end else begin 
        //     $display("Error at configure of RCU.");
        //     $finish(-1);
        // end 
        // $display("SID for this one: ", sid);

        // return c_to_store;

        if (tpl_1(new_config) matches tagged Valid .mmu_cfg) begin
            case (mmu_cfg) matches
            // Extract the BinaryMapConfig and pass it to the BinaryMap backend
            tagged Tag_Matmul .bm_cfg: begin
                let state_new <- binarymap.allocate_raw( tuple2( tagged Valid bm_cfg
                                                        , tpl_2(new_config) ) );
                state = state_new;
            end
            endcase
        end

        return state;
    endmethod
endmodule 