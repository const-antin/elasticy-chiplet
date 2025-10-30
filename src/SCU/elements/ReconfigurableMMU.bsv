import Types::*;
import InputAdapter::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import ReconfigurableMU::*;
import PreemptionTable::*;
import StmtFSM::*;
import ReconfigurationFIFO::*;
import ConfigReg::*;
import ReconfigurableCU::*;

typedef 4 BINARYMAP_NUM_INPUTS;
typedef 4 BINARYMAP_NUM_OUTPUTS;

typedef Tuple2#(Maybe#(BinaryMapConfig), Maybe#(BinaryMapState)) ReconfigurableMMUSnapshot;
typedef BinaryMapState ReconfigurableMMUState;

interface ReconfigurableMatmulUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableMMUState)) configure(ReconfigurableMMUSnapshot new_config);
    method Bool active();
endinterface 

module mkReconfigurableMMUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs, 
    Bit#(4) id
) (ReconfigurableMatmulUnit_IFC);

    ALU alu <- mkALU();
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(SelectedCU) selected_cu <- mkReg(None_Selected);
    
    let binarymap <- mkBinaryMap(alu.compute_binary, inputs, outputs, selected_cu);

    rule pass_none if (selected_cu == None_Selected && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (inputs[i].notEmpty &&& outputs[i].notFull) begin
                outputs[i].enq(inputs[i].first);
                inputs[i].deq;
            end
        end     
    endrule 
    
    method ActionValue#(Maybe#(ReconfigurableMMUState)) configure(ReconfigurableMMUSnapshot new_config);
        reconfiguring.send();  // Prevent pass_none and other rules from firing
        Maybe#(ReconfigurableMMUState) state = tagged Invalid;
        let state_ <- binarymap.allocate_raw(new_config);
        state = state_;

        selected_cu <= isValid(tpl_1(new_config)) ? BinaryMap_Selected : None_Selected;
        return state;
    endmethod

    method Bool active();
        return binarymap.active();
    endmethod
endmodule 

module mkEmpty (Empty); 
    let ff1 <- replicateM(mkFIFOF());
    let ff2 <- replicateM(mkFIFOF());
    let mmu <- mkReconfigurableMMUnit(ff1, ff2, 0);

    ReconfigurableMMUSnapshot cfg = tuple2(tagged Valid BinaryMapConfig {input_idx: cons(0, cons(1, nil)), output_idx: 0}, tagged Invalid);

    mkAutoFSM(
        seq
            action
                let t <- mmu.configure(cfg);
            endaction 
            ff1[0].enq(ChannelMessage{body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0), id: GlobalPortID{sid: InstructionIdx { id: 0, compute_type: ComputeType_MMU }, pid:0}});
            ff1[1].enq(ChannelMessage{body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0), id: GlobalPortID{sid: InstructionIdx { id: 0, compute_type: ComputeType_MMU }, pid:1}});
            action 
                let first = ff2[0].first;
                ff2[0].deq;
                $display("Output: ", fshow(first));
            endaction 
        endseq
    );

endmodule