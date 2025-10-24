import Types::*;
import InputAdapter::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import ReconfigurableMU::*;
import ReconfigurableCU::*;
import PreemptionTable::*;
import StmtFSM::*;
import ConfigReg::*;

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
    method Bool active();
endinterface 

module mkReconfigurableMMUUnit#(
    Vector#(BINARYMAP_NUM_INPUTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(BINARYMAP_NUM_OUTPUTS, FIFOF#(ChannelMessage)) outputs, 
    Bit#(4) id
) (ReconfigurableMatmulUnit_IFC);

    // TODO: Actually insert ALU logic
    let alu <- mkALU();
    Reg#(Bool) any <- mkConfigReg(False);

    let binarymap <- mkBinaryMap(alu.compute_binary, inputs, outputs);

    rule pass_none if (!any);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (inputs[i].notEmpty &&& outputs[i].notFull) begin
                outputs[i].enq(inputs[i].first);
                inputs[i].deq;
            end
        end     
    endrule 

    
    method ActionValue#(Maybe#(ReconfigurableMMUState)) configure(ReconfigurableMMUSnapshot new_config);
            Bool new_any = False;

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
                        new_any = True;

            case (mmu_cfg) matches
            // Extract the BinaryMapConfig and pass it to the BinaryMap backend
            tagged Tag_Matmul .bm_cfg: begin
                let state_new <- binarymap.allocate_raw( tuple2( tagged Valid bm_cfg
                                                        , tpl_2(new_config) ) );
                state = state_new;
            end
            endcase
        end
        any <= new_any;

        return state;
    endmethod

    method Bool active();
        return binarymap.active();
    endmethod
endmodule 