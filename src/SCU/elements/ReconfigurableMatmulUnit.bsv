import Types::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import PreemptionTable::*;
import StmtFSM::*;
import ReconfigurationFIFO::*;
import ConfigReg::*;
import Configs::*;
import ReconfigurableScalarUnit::*;
import SpecialFIFOs::*;
// import TileMMU_Pure::*;

typedef 4 BINARYMAP_NUM_INPUTS;
typedef 4 BINARYMAP_NUM_OUTPUTS;
    

module mkMatmulALU(ALU);
    // Reg#(void) done <- mkRegU;
    // TileMMU_IFC tmmu <- mkTileMMU_Pure();

    method Tile compute_unary(Tile x, Opcode opc);
        return ?;
    endmethod

    method Tile compute_binary(Tile x, Tile y, Opcode opc);
        return ?;
    endmethod
endmodule 

interface ReconfigurableMatmulUnit;
    method ActionValue#(Maybe#(ReconfigurableMatmulUnitState)) set_new_config(Maybe#(ReconfigurableMatmulUnitConfig) cfg);
    method Action set_state(Maybe#(ReconfigurableMatmulUnitState) st);
    method Bool active();
endinterface 

module mkReconfigurableMatmulUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableMatmulUnit);

    ALU alu <- mkMatmulALU();
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(SelectedCU) selected_cu <- mkReg(None_Selected);
    Reg#(Maybe#(ReconfigurableMatmulUnitConfig)) last_cfg <- mkReg(tagged Invalid);
    
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) core_inputs <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) core_outputs <- replicateM(mkPipelineFIFOF);

    let binarymap <- mkBinaryMap(alu.compute_binary, core_inputs, core_outputs, selected_cu, my_id, id);

    Wire#(Vector#(NUM_PORTS, Bool)) input_used <- mkDWire(replicate(False));
    Wire#(Vector#(NUM_PORTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));
    Wire#(Vector#(NUM_PORTS, Maybe#(ChannelMessage))) core_inputs_staging <- mkDWire(replicate(tagged Invalid));
    Wire#(Vector#(NUM_PORTS, Bool)) core_output_used <- mkDWire(replicate(False));
    Wire#(Vector#(NUM_PORTS, Maybe#(ChannelMessage))) adapt_out_staging <- mkDWire(replicate(tagged Invalid));

    // Adapt incoming: Tag_Inner for my stream -> Tag_Data for core; otherwise passthrough
    rule compute_adapt_in if (!reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) core_staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Bool) used = replicate(False);

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (inputs[i].notEmpty) begin
                let m = inputs[i].first;
                if (m.body matches tagged Tag_Inner .d &&& isValid(my_id) &&& m.id.sid == my_id.Valid.sid &&& tpl_3(d) == unpack(zeroExtend(id))) begin
                    core_staging[i] = tagged Valid ChannelMessage { body: tagged Tag_Data tuple2(tpl_1(d), tpl_2(d)), id: m.id, ctr: m.ctr };
                    used[i] = True;
                end else begin
                    if (outputs[i].notFull) begin
                        staging[i] = tagged Valid m;
                        used[i] = True;
                    end
                end
            end
        end

        input_used <= used;
        compute_outputs <= staging;
        core_inputs_staging <= core_staging;
    endrule

    // Adapt outgoing: Tag_Data from core -> Tag_Inner (stage+1)
    rule compute_adapt_out if (!reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Bool) used = replicate(False);

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (core_outputs[i].notEmpty &&& outputs[i].notFull) begin
                let m = core_outputs[i].first;
                if (m.body matches tagged Tag_Data .d) begin
                    staging[i] = tagged Valid ChannelMessage { body: tagged Tag_Inner tuple3(tpl_1(d), tpl_2(d), unpack(zeroExtend(id)) + 1), id: m.id, ctr: m.ctr };
                end else begin
                    staging[i] = tagged Valid m;
                end
                used[i] = True;
            end
        end

        core_output_used <= used;
        adapt_out_staging <= staging;
    endrule

    rule compute_pass_none if (selected_cu == None_Selected && !reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Bool) used = replicate(False);

        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (inputs[i].notEmpty &&& outputs[i].notFull) begin
                staging[i] = tagged Valid inputs[i].first;
                used[i] = True;
            end
        end

        input_used <= used;
        compute_outputs <= staging;
    endrule

    rule passthrough if (!reconfiguring);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            // Prioritize adapt_out_staging over compute_outputs to avoid conflicts
            if (adapt_out_staging[i] matches tagged Valid .msg &&& outputs[i].notFull) begin
                outputs[i].enq(msg);
            end else if (compute_outputs[i] matches tagged Valid .msg &&& outputs[i].notFull) begin
                outputs[i].enq(msg);
            end
            if (input_used[i] &&& inputs[i].notEmpty) begin
                inputs[i].deq;
            end
            if (core_inputs_staging[i] matches tagged Valid .msg &&& core_inputs[i].notFull) begin
                core_inputs[i].enq(msg);
            end
            if (core_output_used[i] &&& core_outputs[i].notEmpty) begin
                core_outputs[i].deq;
            end
        end
    endrule 
    
    method ActionValue#(Maybe#(ReconfigurableMatmulUnitState)) set_new_config(Maybe#(ReconfigurableMatmulUnitConfig) cfg);
        reconfiguring.send();  // Prevent pass_none and other rules from firing
        last_cfg <= cfg;
        // Only BinaryMap is supported internally; cfg is already BinaryMapConfig (aliased type)
        let state <- binarymap.set_new_config_raw(cfg);
        selected_cu <= isValid(cfg) ? BinaryMap_Selected : None_Selected;
        return state;
    endmethod

    method Action set_state(Maybe#(ReconfigurableMatmulUnitState) st);
        reconfiguring.send();
        // Push state into child (only BinaryMap supported)
        let _ <- binarymap.set_state_raw(st);
    endmethod

    method Bool active();
        return binarymap.active();
    endmethod
endmodule 

module mkEmpty (Empty); 
    let ff1 <- replicateM(mkFIFOF());
    let ff2 <- replicateM(mkFIFOF());
    Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);
    let matmulunit <- mkReconfigurableMatmulUnit(ff1, ff2, test_my_id, 0);

    ReconfigurableMatmulUnitSnapshot cfg = tuple2(tagged Valid BinaryMapConfig {input_idx: cons(0, cons(1, nil)), output_idx: 0}, tagged Invalid);

    mkAutoFSM(
        seq
            action
                let t <- matmulunit.set_new_config(tpl_1(cfg));
            endaction 
            ff1[0].enq(ChannelMessage{body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0), id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_MMU }, pid:0}});
            ff1[1].enq(ChannelMessage{body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0), id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_MMU }, pid:1}});
            action 
                let first = ff2[0].first;
                ff2[0].deq;
                $display("Output: ", fshow(first));
            endaction 
        endseq
    );

endmodule