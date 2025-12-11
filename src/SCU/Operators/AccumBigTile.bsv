
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import Configs::*;

interface AccumBigTile_IFC;
    interface RecvCommit#(ChannelMessage) recv_from_ext;
    interface SendCommit#(Maybe#(ChannelMessage)) send_to_ext;
    interface RecvCommit#(ChannelMessage) recv_from_pmu;
    interface SendCommit#(Maybe#(ChannelMessage)) send_to_pmu;

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

enum dequeue_from {
    Dequeue_From_Ext,
    Dequeue_From_Pmu,
    Dequeue_From_Both,
} dequeue_from deriving (Bits, FShow, Eq);

module mkAccumBigTile#(
    // Interface to ALU
    function Tile compute_binary(Tile x, Tile y, Opcode opc),
    Bit#(4) stage_position
    ) (AccumBigTile_IFC);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(StopToken) rank <- mkReg(0);
    
    Reg#(Opcode) opc <- mkReg(ADD_BF16);

    Reg#(AccumBigTileState) state <- mkReg(AccumBigTile_Fill);
    
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_from_ext <- mkWire;
    Wire#(ChannelMessage) input_from_pmu <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_to_ext <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) output_to_pmu <- mkDWire(tagged Invalid);

    Wire#(dequeue_from) dequeue_from <- mkWire;

    rule compute if (configured == CONFIGURED &&& input_idx[0] != input_idx[1] &&& output_idx[0] != output_idx[1] && !reconfiguring);
        if (input_from_ext.body matches tagged Tag_Data .cur &&& state == AccumBigTile_Fill) begin 
            let st = tpl_2(cur.body.Tag_Data);
            output_to_pmu <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile tpl_1(cur.body.Tag_Data).Tag_Tile, st), id: cur.id};
            input_from_ext_used.send();
            if (st >= rank) begin
                next_state <= AccumBigTile_Drain;
            end else if (st == 2) begin 
                next_state <= AccumBigTile_Accum;
            end
            activityWire <= True;
        end // accumulate 
        else if (input_fifos[input_idx[0]].notEmpty &&& input_fifos[input_idx[1]].notEmpty &&& output_fifos[output_idx[0]].notFull &&& state == AccumBigTile_Accum) begin 
            let cur = input_from_ext.first;
            let acc = input_from_pmu.first;
            let out = compute_binary(tpl_1(cur.body.Tag_Data).Tag_Tile, tpl_1(acc.body.Tag_Data).Tag_Tile, opc);

            let st = tpl_2(cur.body.Tag_Data);
            if (st >= rank) begin
                state <= AccumBigTile_Drain;
            end

            compute_outputs[0] <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile out, st), id: cur.id};
            input_used[0] <= True;
            input_used[1] <= True;
            activityWire <= True;
        end // drain
        else if (input_fifos[input_idx[1]].notEmpty &&& output_fifos[output_idx[1]].notFull &&& state == AccumBigTile_Drain) begin 
            let cur_in = input_fifos[input_idx[1]].first.body;

            let data = cur_in.Tag_Data;
            let st = tpl_2(data);

            StopToken out_st;
            if (st >= rank) begin
                out_st = st - rank + 2;
            end else begin 
                out_st = st;
            end

            if (st >= rank) begin  
                state <= AccumBigTile_Fill;
            end

            compute_outputs[1] <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile tpl_1(data).Tag_Tile, out_st), id: input_fifos[input_idx[1]].first.id};
            input_used[1] <= True;
            activityWire <= True;
        end
    endrule
    
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        configured <= NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AccumBigTile .x) begin 
            rank <= x.rank; opc <= x.opc;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end

        Maybe#(ReconfigurableComputeUnitState) st = tagged Invalid;
        if (prev_configured == CONFIGURED) begin 
            st = tagged Valid tagged Tag_AccumBigTile state;
        end
        return st;
    endmethod
    
    method Action set_state(ReconfigurableComputeUnitState st);
        if (st matches tagged Tag_AccumBigTile .s &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin 
            state <= s;
            configured <= CONFIGURED;
        end 
    endmethod

    method Action set_default_config();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            state <= AccumBigTile_Fill;
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod

    interface RecvCommit recv_from_ext;
        method Action datain(ChannelMessage msg);
            input_from_ext <= msg;
        endmethod

        method Bool accept();
            return input_from_ext_used;
        endmethod
    endinterface
    
    interface SendCommit send_to_ext;
        method Action ack();
            input_from_ext_used.send();
            activityWire <= True;
        endmethod

        method Maybe#(ChannelMessage) dataout();
            return output_to_ext;
        endmethod
    endinterface
    
    interface RecvCommit recv_from_pmu;
        method Action datain(ChannelMessage msg);
            input_from_pmu <= msg;
        endmethod

        method Bool accept();
            return input_from_pmu_used;
        endmethod
    endinterface
    
    interface SendCommit send_to_pmu;
        method Action ack();
            input_from_pmu_used.send();
            activityWire <= True;
        endmethod

        method Maybe#(ChannelMessage) dataout();
            return output_to_pmu;
        endmethod
    endinterface
endmodule