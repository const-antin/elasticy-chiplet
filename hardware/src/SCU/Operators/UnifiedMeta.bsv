import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import MetaInstructions::*;
import MetaDecode::*;
import MetaControlTypes::*;
import MetaControl::*;
import DebugCommon::*;

interface UnifiedMeta_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recv;
    interface Vector#(NUM_PORTS, SendCommit#(Maybe#(ChannelMessageBits))) send;
    method Action set_instruction(Maybe#(MetaInstruction) instruction, StreamID sid);
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) cfg, StreamID sid);
    method Bool all_outputs_end_token_dequeued();
endinterface

function MetaHeader metaHeader(Maybe#(ChannelMessageBits) bits);
    MetaHeader h = MetaHeader {valid: False, data_token: False, end_token: False,
        tile_payload: False, st: 0, tst: 0, low: 0, selector: 0, id: unpack(0)};
    if (bits matches tagged Valid .b) begin
        ChannelMessage m = unpack(b);
        h.valid = True; h.id = m.id;
        case (m.body) matches
            tagged Tag_Data {.payload, .st, .tst}: begin
                h.data_token = True; h.st = st; h.tst = tst;
                if (payload matches tagged Tag_Tile .tile) begin
                    h.tile_payload = True;
                    h.low = unpack(resize(tile)); h.selector = resize(tile);
                end
            end
            tagged Tag_EndToken: h.end_token = True;
            default: h.valid = False;
        endcase
    end
    return h;
endfunction

// The only wide logic: input selection, simple generated values, metadata
// replacement and output selection. No wide register, queue, accumulator or
// payload-holding pipeline exists anywhere in this module.
// Keep repeated renderers combinational while sharing compiler elaboration.
(* noinline *)
function ChannelMessageBits metaRender(MetaResult r, Scalar fill,
                                      Vector#(NUM_PORTS, Maybe#(ChannelMessageBits)) inputs);
    ChannelMessage source = unpack(fromMaybe(0, inputs[r.input_port]));
    Data payload = tagged Tag_Tile 0;
    if (source.body matches tagged Tag_Data {.p, .st, .tst}) payload = p;
    case (r.payload)
        MetaFillPayload: payload = tagged Tag_Tile scalar_to_tile(fill);
        MetaIntegerPayload, MetaSelectorPayload: payload = tagged Tag_Tile resize(r.value);
        default: begin end
    endcase
    if (payload matches tagged Tag_Ref {.address, .free}) begin
        if (r.reference_op != MetaPreserveReference)
            payload = tagged Tag_Ref tuple2(address, r.reference_op == MetaFreeReference);
    end
    return pack(ChannelMessage {id: r.id,
        body: r.payload == MetaEndPayload ? tagged Tag_EndToken :
            tagged Tag_Data tuple3(payload, r.st, r.tst)});
endfunction

module mkUnifiedMeta#(Bit#(4) stage_position)(UnifiedMeta_IFC);
    Reg#(MetaInstruction) instruction <- mkReg(defaultMetaInstruction);
    Reg#(MetaState) state <- mkReg(initialMetaState(unpack(0)));
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) completed <- mkReg(True);
    Reg#(Bit#(NUM_PORTS)) taken <- mkReg(0);
    PulseWire reconfiguring <- mkPulseWireOR;
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessageBits))) input_bits <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessageBits))) output_bits <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) acknowledged <- replicateM(mkDWire(False));
    Wire#(Bit#(NUM_PORTS)) consumed <- mkDWire(0);
    Wire#(MetaDecision) decision <- mkDWire(emptyMetaDecision(state));

    rule evaluate(!reconfiguring && configured);
        let headers = map(metaHeader, readVReg(input_bits));
        // Internal Select controls contain no tile storage. r5 counts only
        // jointly committed init emissions; output stalls cannot advance it.
        Bool autonomous = instruction.flow == MetaContexts && instruction.parameters[1] == 1;
        if (autonomous) begin
            MetaHeader control = headers[0];
            control.valid = True; control.tile_payload = True;
            control.data_token = state.r[5] < instruction.parameters[2];
            control.end_token = !control.data_token;
            control.low = instruction.parameters[3];
            control.id = state.saved_id; control.st = 0; control.tst = 0;
            headers[0] = control; headers[2] = control;
        end
        MetaDecision d = metaControl(instruction, state, headers);
        if (autonomous) begin
            if (d.valid && !d.terminal && d.consume[0] == 1)
                d.next_state.r[5] = state.r[5] + 1;
            // Virtual controls never acknowledge a physical input lane.
            d.consume = d.consume & 2;
            d.idle_consume = d.idle_consume & 2;
        end
        // Select requires a positive trip count shared by the contexts of
        // an interleaved round (in count-driven mode; stop_rank > 0 reads
        // stop tokens from headers[2] instead of an integer trip count).
        if (!completed && instruction.flow == MetaContexts && instruction.parameters[5] == 0 &&
            d.valid && !d.terminal && d.offers[0] == 1 && state.r[0] == 0) begin
            UInt#(16) trip_count = truncate(headers[2].low);
            if (trip_count == 0) begin
                $display("ERROR Select requires a positive trip count");
                $finish(1);
                d = emptyMetaDecision(state);
            end else if (state.r[2] != 0 && zeroExtend(trip_count) != state.r[1]) begin
                $display("ERROR Select contexts require equal trip counts");
                $finish(1);
                d = emptyMetaDecision(state);
            end
        end
        // A stream that needs padding cannot progress without a pad value.
        // Diagnose the malformed shape instead of retaining its closing head
        // forever. The upstream contract must supply complete chunks/grids
        // when padding is disabled.
        if (!completed && !instruction.pad_enabled && headers[0].valid) begin
            Bool missing_pad = False;
            if (instruction.flow == MetaChunk && instruction.parameters[1] == 0 && headers[0].data_token)
                missing_pad = state.phase == 1 ||
                    (headers[0].st != 0 && state.r[0] + 1 != instruction.parameters[0]);
            if (instruction.flow == MetaGridChunk) begin
                Bool origin = state.r[0] == 0 && state.r[1] == 0 && state.r[2] == 0;
                Bool last = state.r[0] + 1 == instruction.parameters[0] &&
                    state.r[1] + 1 == instruction.parameters[2] && state.r[2] + 1 == instruction.parameters[1];
                missing_pad = state.phase != 0 ||
                    (headers[0].end_token && !origin && !last) ||
                    (headers[0].data_token && headers[0].st > 2 && !last);
            end
            if (missing_pad) begin
                $display("ERROR incomplete reshape requires a padding value");
                $finish(1);
                d = emptyMetaDecision(state);
            end
        end
        if (completed) begin
            // Scan feedback End may follow the output End around a loop.
            if (instruction.flow != MetaContexts) d = emptyMetaDecision(state);
            d.valid = False; d.offers = 0;
        end
        decision <= d;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            if (d.valid && d.offers[i] == 1 && taken[i] == 0)
                output_bits[i] <= tagged Valid metaRender(d.results[i], instruction.fill, readVReg(input_bits));
    endrule

    rule commit(!reconfiguring && configured);
        let d = decision;
        Bit#(NUM_PORTS) ack = pack(readVReg(acknowledged));
        Bit#(NUM_PORTS) all_taken = taken | ack;
        Bool fire = d.valid && ((all_taken & d.offers) == d.offers);
        consumed <= d.idle_consume | (fire ? d.consume : 0);
        state <= fire ? d.next_state : d.idle_state;
        if (fire) begin
            taken <= 0;
            if (d.terminal) completed <= True;
            if (instruction.flow == MetaTransfer && metaEnabled(instruction.outputs) == 0) begin
                if (input_bits[0] matches tagged Valid .b) begin
                    ChannelMessage m = unpack(b);
                    // Keep the legacy Printer's cycle-stamped wording: membench
                    // parses these lines for store/load throughput, keying on
                    // "[CC: n]" plus these two phrases (see test_membench.py,
                    // which encodes them). The unified printer replaced
                    // Printer.bsv in the datapath, so dropping the format left
                    // membench unable to measure anything.
                    let t <- get_time();
                    if (m.body matches tagged Tag_EndToken)
                        $display("[CC: %d] Printer received end token", t);
                    else
                        $display("[CC: %d] Printer received message: ", t, fshow(m));
                end
            end
        end else taken <= all_taken;
    endrule

    function Action configure(Maybe#(MetaInstruction) new_instruction, StreamID sid);
        action
            reconfiguring.send;
            MetaInstruction c = fromMaybe(defaultMetaInstruction, new_instruction);
            if (isValid(new_instruction) && !validMetaInstruction(c)) begin
                $display("ERROR unsupported MU instruction composition");
                $finish(1);
            end
            instruction <= c;
            GlobalPortID id = GlobalPortID {sid: sid, pid: zeroExtend(fromMaybe(0, c.outputs[0]))};
            state <= initialMetaState(id);
            configured <= isValid(new_instruction);
            completed <= !isValid(new_instruction);
            taken <= 0;
        endaction
    endfunction
    function RecvCommit#(ChannelMessageBits) mkRecv(Integer i);
        return interface RecvCommit;
            method Action datain(ChannelMessageBits bits); input_bits[i] <= tagged Valid bits; endmethod
            method Bool accept(); return consumed[i] == 1; endmethod
        endinterface;
    endfunction
    function SendCommit#(Maybe#(ChannelMessageBits)) mkSend(Integer i);
        return interface SendCommit;
            method Action ack(); acknowledged[i] <= True; endmethod
            method Maybe#(ChannelMessageBits) dataout(); return output_bits[i]; endmethod
        endinterface;
    endfunction
    method Action set_instruction(Maybe#(MetaInstruction) new_instruction, StreamID sid);
        configure(new_instruction, sid);
    endmethod
    method Action set_new_config(Maybe#(ReconfigurableMetaUnitConfig) cfg, StreamID sid);
        configure(fmap(decodeMetaInstruction, cfg), sid);
    endmethod
    interface recv = genWith(mkRecv);
    interface send = genWith(mkSend);
    method Bool all_outputs_end_token_dequeued();
        // Select must emit output End before feedback End can traverse its
        // loop. Keep emission independent, but do not release the configuration
        // until trigger (when used), feedback and ctr_max Ends have been consumed.
        Bit#(NUM_PORTS) expected_ends = (instruction.parameters[5] > 0) ? 6 : 7;
        return completed && (!configured || instruction.flow != MetaContexts
                             || (state.ended & expected_ends) == expected_ends);
    endmethod
endmodule
