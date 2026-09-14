import Parameters::*;
import Vector::*;
import MetaInstructions::*;
import MetaControlTypes::*;
import MetaComplexControl::*;

function Action require(Bool predicate, String message);
    action
        if (!predicate) begin $display("FAIL %s", message); $finish(1); end
    endaction
endfunction
(* synthesize *)
module mkMetaComplexControlTest(Empty);
    rule test;
        GlobalPortID id = GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_MU}, pid: 0};
        MetaHeader absent = MetaHeader {valid: False, data_token: False, end_token: False,
            tile_payload: False, st: 0, tst: 0, low: 0, selector: 0, id: id};
        MetaHeader real_header = absent;
        real_header.valid = True; real_header.data_token = True; real_header.tile_payload = True;
        MetaHeader ending = absent; ending.valid = True; ending.end_token = True;
        Vector#(NUM_PORTS, MetaHeader) h = replicate(absent);
        MetaInstruction c = defaultMetaInstruction;
        c.outputs[0] = tagged Valid 0;
        MetaState s = initialMetaState(id);
        c.flow = MetaChunk; c.parameters[0] = 3; c.pad_enabled = True;
        h[0] = real_header; h[0].st = 1; h[0].tst = 2;
        MetaDecision d = metaComplexControl(c,s,h);
        require(d.valid && d.consume == 0 && d.results[0].st == 0 && d.results[0].tst == 2, "chunk closes real input before padding");
        s = d.next_state; d = metaComplexControl(c,s,h);
        require(d.valid && d.consume == 0 && d.results[0].payload == MetaFillPayload && d.results[0].st == 0, "chunk first pad");
        s = d.next_state; d = metaComplexControl(c,s,h);
        require(d.consume == 1 && d.results[0].st == 2 && d.results[0].tst == 0, "chunk final pad consumes original");
        c.flow = MetaGridChunk; c.parameters[0] = 1; c.parameters[1] = 3; c.parameters[2] = 2;
        s = initialMetaState(id); h[0] = real_header;
        d = metaComplexControl(c,s,h); s = d.next_state; h[0] = ending;
        for (Integer k = 0; k < 5; k = k + 1) begin
            d = metaComplexControl(c,s,h);
            require(d.valid && !d.terminal && d.consume == 0 && d.results[0].payload == MetaFillPayload, "grid End padding retains End upstream");
            s = d.next_state;
        end
        d = metaComplexControl(c,s,h);
        require(d.terminal && d.consume == 1, "grid End after full padding");
        c.flow = MetaGather; c.rank = 1;
        c.parameters[0] = 0; c.parameters[1] = 9; c.parameters[2] = 2; c.parameters[3] = 5;
        s = initialMetaState(id); h = replicate(absent);
        h[0] = real_header; h[0].selector = 130; h[0].st = 2;
        h[1] = real_header; h[1].st = 1;
        h[2] = real_header; h[2].st = 1;
        d = metaComplexControl(c,s,h);
        require(d.valid && d.consume == 2 && d.idle_consume == 1 && d.results[0].input_port == 1 && d.results[0].st == 3, "gather fresh selector plus data II1");
        MetaDecision retry = metaComplexControl(c,d.idle_state,h);
        require(retry.results == d.results && retry.consume == d.consume && retry.idle_consume == 0, "gather stable after selector accepted under stall");
        s = d.next_state; h[0] = absent; d = metaComplexControl(c,s,h);
        require(d.valid && d.consume == 4 && d.results[0].input_port == 2 && !d.next_state.locked && d.next_state.mask == 0, "gather next singleton without pick bubble");
        s = d.next_state; h[0] = ending; d = metaComplexControl(c,s,h);
        require(d.terminal, "gather selector End");
        c.flow = MetaMerge; c.outputs[1] = tagged Valid 1; c.rank = 1;
        c.parameters[0] = 2; c.parameters[1] = 6; c.parameters[2] = 0;
        s = initialMetaState(id); h = replicate(absent); h[1] = real_header; h[1].st = 1;
        d = metaComplexControl(c,s,h);
        require(d.valid && d.offers == 3 && d.consume == 2 && d.results[1].value == 64, "merge singleton data-index pair");
        h[0] = real_header;
        retry = metaComplexControl(c,d.idle_state,h);
        require(retry.results == d.results && retry.consume == d.consume, "merge freezes arbitration across stalls");
        s = d.next_state; h[0] = ending; h[1] = absent;
        d = metaComplexControl(c,s,h); require(d.valid && d.offers == 0 && d.consume == 1, "merge silent first End");
        s = d.next_state; h[0] = absent; h[1] = ending;
        d = metaComplexControl(c,s,h); require(d.terminal && d.offers == 3 && d.consume == 2, "merge final End pair");
        c.flow = MetaContexts; c.parameters[0] = 2; c.initial_st = 1; c.initial_tst = 2;
        s = initialMetaState(id); h = replicate(absent);
        h[0] = real_header; h[2] = real_header; h[2].low = 2;
        for (Integer k = 0; k < 2; k = k + 1) begin
            d = metaComplexControl(c,s,h);
            require(d.valid && d.consume == 5 && d.results[0].payload == MetaFillPayload && d.results[0].tst == 2 && d.results[1].value == fromInteger(k), "contexts initial round and indices");
            s = d.next_state;
        end
        h[0] = ending; h[2] = ending; h[1] = real_header; h[1].tst = 2;
        for (Integer k = 0; k < 2; k = k + 1) begin
            d = metaComplexControl(c,s,h);
            require(d.valid && d.consume == 2 && d.results[0].payload == MetaForwardPayload && d.results[0].tst == 3 && d.results[1].value == fromInteger(k+2), "contexts final feedback round");
            s = d.next_state; h[0] = absent; h[2] = absent;
        end
        for (Integer k = 0; k < 2; k = k + 1) begin
            d = metaComplexControl(c,s,h);
            require(!d.valid && d.idle_consume == 2, "contexts discard final stale folds");
            s = d.idle_state;
        end
        h[1] = absent; d = metaComplexControl(c,s,h);
        require(d.terminal && d.offers == 3, "contexts End only after discards");
        $display("PASS narrow complex control: chunk/grid padding, gather II1/stall, merge frozen arbitration/Ends, contexts rounds/discards/Ends");
        $finish(0);
    endrule
endmodule
