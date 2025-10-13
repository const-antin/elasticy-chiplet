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

typedef Tuple2#(Maybe#(BinaryMapConfig), Maybe#(BinaryMapState)) ReconfigurableMMUSnapshot;
typedef BinaryMapState ReconfigurableMMUState;
typedef BinaryMapConfig ReconfigurableMMUConfig;

// Definition of encompassing unit 
interface ReconfigurableMatmulUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableMMUState)) configure(ReconfigurableMMUSnapshot new_config);
endinterface 

module mkReconfigurableMMU#(
    Vector#(NUM_INPUTS, GetS#(ChannelMessage)) inputs,
    Vector#(NUM_OUTPUTS, Put#(ChannelMessage)) outputs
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
        let c_to_store <- binarymap.allocate_raw(new_config);

        let sid = 0;
        if (tpl_1(new_config) matches tagged Valid .v) begin 
            $display("The StreamID is ", fshow(v));
        end else begin 
            $display("Error at configure of RCU.");
            $finish(-1);
        end 
        $display("SID for this one: ", sid);

        return c_to_store;
    endmethod
endmodule 