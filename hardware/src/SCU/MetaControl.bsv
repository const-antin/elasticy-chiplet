import Parameters::*;
import Vector::*;
import MetaInstructions::*;
import MetaControlTypes::*;
import MetaComplexControl::*;

function StopToken metaStop(MetaStopOp op, StopToken st, StopToken rank);
    case (op)
        MetaPromote: return st >= rank ? st + 1 : st;
        MetaFlatten: return st >= rank ? st - 1 : st;
        MetaClamp: return min(st, rank);
        default: return st;
    endcase
endfunction

// Common transport recurrence. Register roles: r0 count/column, r1 row,
// r2 rotating lane. All arithmetic is on control fields, never payloads.
function MetaDecision metaTransferControl(MetaInstruction c, MetaState s,
                                         Vector#(NUM_PORTS, MetaHeader) h);
    MetaDecision d = emptyMetaDecision(s);
    Bit#(NUM_PORTS) active = metaEnabled(c.outputs);
    Bit#(NUM_PORTS) inputs = metaEnabled(c.inputs);
    LocalPortID lane = truncate(s.r[2]);
    LocalPortID src = 0;
    Bit#(NUM_PORTS) recipients = 1 & active;
    Bit#(NUM_PORTS) consume = 1;
    Bool available = h[0].valid;
    Bool end_now = h[0].end_token;
    StopToken st = h[0].st;
    TileSt tst = h[0].tst;

    case (c.route)
        MetaMulticast: recipients = active;
        MetaAlternateOutput, MetaGridScatter, MetaStepScatter: begin
            recipients = metaLane(lane) & active;
            if (end_now) recipients = active;
        end
        MetaAlternateInput: begin
            src = lane; consume = metaLane(src);
            available = h[0].valid && h[1].valid;
            end_now = h[0].end_token && h[1].end_token;
            if (end_now) consume = 3;
            else available = available && h[src].data_token;
            st = h[src].st; tst = h[src].tst;
            LocalPortID other = 1 - src;
            if (h[other].end_token && !end_now) begin st = st + 1; tst = tst + 1; end
        end
        MetaPair: begin
            available = h[0].valid && h[1].valid &&
                ((h[0].data_token && h[1].data_token) || (h[0].end_token && h[1].end_token));
            end_now = h[0].end_token && h[1].end_token;
            consume = 3; recipients = active; st = h[1].st;
        end
        MetaPartition: begin
            src = 1;
            available = h[0].valid && h[1].valid &&
                ((h[0].data_token && h[0].tile_payload && h[1].data_token) ||
                 (h[0].end_token && h[1].end_token));
            end_now = h[0].end_token && h[1].end_token;
            st = h[1].st; tst = h[1].tst;
            recipients = end_now ? active : truncate(h[0].selector >> c.parameters[0]) & active;
            consume = (end_now || st >= c.rank || c.rank == 0) ? 3 : 2;
        end
        MetaRoundRobinInput, MetaStepInput: begin
            // Skip already ended lanes without spending a cycle on each.
            for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1)
                if (s.ended[lane] == 1) lane = truncate(metaWrap(extend(lane), c.parameters[0]));
            src = lane; consume = metaLane(src);
            available = h[src].valid;
            end_now = h[src].end_token;
            st = h[src].st; tst = h[src].tst;
            if (c.route == MetaRoundRobinInput && extend(src) + 1 < c.parameters[0]) st = 0;
            if (end_now && available) begin
                d.next_state.ended = s.ended | metaLane(src);
                d.next_state.r[2] = metaWrap(extend(src), c.parameters[0]);
                d.next_state.r[0] = 0;
                recipients = ((d.next_state.ended & inputs) == inputs) ? active : 0;
            end
        end
        default: begin end
    endcase

    if (c.predicate == MetaIndexFilter) begin
        available = h[0].valid && h[1].valid &&
            ((h[0].data_token && h[1].data_token && h[1].tile_payload) ||
             (h[0].end_token && h[1].end_token));
        end_now = h[0].end_token && h[1].end_token;
        consume = 3;
        UInt#(16) index = truncate(h[1].low);
        UInt#(16) tc = truncate(c.parameters[0]);
        Bool keep = c.inclusive ? index < tc - 1 : index > 0;
        if (!end_now && !keep) recipients = 0;
    end
    if (c.predicate == MetaLogicalLast && !end_now && tst < c.rank) recipients = 0;

    if (available && (h[src].data_token || end_now)) begin
        d.valid = True; d.consume = consume; d.offers = recipients;
        d.terminal = end_now;
        if ((c.route == MetaRoundRobinInput || c.route == MetaStepInput) && end_now)
            d.terminal = (d.next_state.ended & inputs) == inputs;
        if (!end_now) begin
            case (c.route)
                MetaAlternateInput, MetaAlternateOutput: d.next_state.r[2] = 1 - s.r[2];
                MetaGridScatter: begin
                    // No variable divider: lane wraps independently and resets at row end.
                    Bool row_end = s.r[0] + 1 == c.parameters[2];
                    st = 0;
                    if (s.r[0] + c.parameters[0] >= c.parameters[2])
                        st = s.r[1] + 1 == c.parameters[1] ? h[0].tst + 2 : 1;
                    d.next_state.r[0] = row_end ? 0 : s.r[0] + 1;
                    d.next_state.r[1] = row_end ? metaWrap(s.r[1], c.parameters[1]) : s.r[1];
                    d.next_state.r[2] = row_end ? 0 : metaWrap(s.r[2], c.parameters[0]);
                end
                MetaRoundRobinInput: d.next_state.r[2] = metaWrap(extend(src), c.parameters[0]);
                MetaStepScatter, MetaStepInput: begin
                    UInt#(8) hits = truncate(s.r[0]);
                    if (h[src].st >= c.rank) hits = hits + 1;
                    UInt#(3) threshold_index = zeroExtend(lane) + 1;
                    Bool advance = h[src].st >= c.rank && extend(hits) >= c.parameters[threshold_index];
                    d.next_state.r[0] = advance ? 0 : extend(hits);
                    d.next_state.r[2] = advance ? metaWrap(extend(lane), c.parameters[0]) : extend(lane);
                end
                default: begin end
            endcase
        end
        st = metaStop(c.stop_op, st, c.rank);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            LocalPortID p = c.route == MetaPair ? fromInteger(i) : src;
            d.results[i] = metaForward(h[p], p);
            d.results[i].st = st;
            d.results[i].tst = c.route == MetaPair ? h[p].tst : tst;
            if (end_now) d.results[i].payload = MetaEndPayload;
        end
    end
    return d;
endfunction

function MetaDecision metaControl(MetaInstruction c, MetaState s,
                                 Vector#(NUM_PORTS, MetaHeader) h);
    MetaDecision d = emptyMetaDecision(s);
    Bit#(NUM_PORTS) active = metaEnabled(c.outputs);
    case (c.flow)
        MetaTransfer: d = metaTransferControl(c, s, h);
        MetaRepeat: begin
            if (h[0].valid && h[0].end_token) begin
                d = metaEndDecision(s, active, h[0].id); d.consume = 1;
            end else if (h[0].valid && h[0].data_token) begin
                UInt#(16) count = truncate(s.r[0]);
                UInt#(16) limit = truncate(c.parameters[0]);
                Bool last = count == limit - 1;
                d.valid = True; d.offers = active; d.consume = last ? 1 : 0;
                d.results[0] = metaForward(h[0], 0);
                d.results[0].st = last ? h[0].st + 1 : 0;
                d.results[0].reference_op = last ? MetaFreeReference : MetaClearReference;
                d.next_state.r[0] = last ? 0 : extend(count + 1);
                if (limit == 0) begin
                    d.offers = 0; d.consume = 1; d.next_state.r[0] = 0;
                end
            end
        end
        MetaReference: begin
            if (s.ended == 3) d = metaEndDecision(s, active, s.saved_id);
            else if (s.ended == 0 && h[0].valid && h[1].valid && h[0].data_token && h[1].data_token) begin
                Bool consume_data = c.reference_skip ? h[1].st > c.rank : h[1].st >= c.rank;
                Bool skip = c.reference_skip && h[1].st < c.rank;
                d.valid = True; d.offers = skip ? 0 : active;
                d.consume = consume_data ? 3 : 2;
                d.results[0] = metaForward(h[0], 0);
                d.results[0].st = c.reference_skip ? (consume_data ? h[0].st + 1 : 0) : h[1].st;
                d.results[0].reference_op = consume_data ? MetaFreeReference : MetaClearReference;
            end else begin
                for (Integer i = 0; i < 2; i = i + 1) begin
                    if (h[i].valid && s.ended[i] == 0 && (h[i].end_token || s.ended != 0)) begin
                        d.idle_consume[i] = 1;
                        if (h[i].end_token) begin
                            d.idle_state.ended[i] = 1; d.idle_state.saved_id = h[i].id;
                        end
                    end
                end
            end
        end
        MetaCount, MetaMarkers: begin
            Bool marker = c.flow == MetaMarkers;
            Bool trigger = c.triggered || marker;
            Bool running = s.phase == 1;
            Bool starting = !running && s.phase == 0 && trigger && h[0].valid && h[0].data_token;
            UInt#(32) count = starting ? 0 : s.r[0];
            UInt#(32) limit = running ? s.r[1] : c.parameters[0];
            if (starting && (c.dynamic_count || marker)) limit = marker ? h[0].low : (h[0].low & 32'hffff);
            StopToken closing_st = starting ? h[0].st + 1 : (trigger ? s.saved_st : 1);
            TileSt closing_tst = starting ? h[0].tst : s.saved_tst;
            GlobalPortID id = marker ? (starting ? h[0].id : s.saved_id) : s.saved_id;
            if (s.phase == 2 || (!running && trigger && h[0].valid && h[0].end_token)) begin
                d = metaEndDecision(s, active, marker && h[0].valid ? h[0].id : id);
                if (trigger && h[0].valid && h[0].end_token) d.consume = 1;
            end else if (running || starting || (!trigger && s.phase == 0)) begin
                // A zero-length counter invocation consumes its trigger without output.
                Bool emit = marker || count < limit;
                Bool last = marker ? count + 1 >= limit : count + 1 == limit;
                d.valid = True; d.offers = emit ? active : 0;
                d.consume = starting ? 1 : 0;
                d.results[0].payload = MetaIntegerPayload;
                d.results[0].value = marker ? (last ? 1 : 2) : zeroExtend(pack(count));
                d.results[0].st = last ? closing_st : (marker ? 2 : 0);
                d.results[0].tst = marker ? (last ? closing_tst + 1 : 0) : closing_tst;
                d.results[0].id = id;
                d.next_state.r[0] = count + 1; d.next_state.r[1] = limit;
                d.next_state.phase = (!emit || last) ? (trigger ? 0 : 2) : 1;
                if (starting) begin
                    d.next_state.saved_st = closing_st; d.next_state.saved_tst = closing_tst;
                    if (marker) d.next_state.saved_id = h[0].id;
                end
                if (marker && starting && !h[0].tile_payload) begin
                    d.results[0] = metaForward(h[0], 0); d.next_state.phase = 0;
                end
            end
        end
        default: d = metaComplexControl(c, s, h);
    endcase
    // Single-result sequencers share multicast and final header editing too.
    // Multi-result joins (Merge/Contexts) keep independent data/index results.
    if (c.flow != MetaTransfer) begin
        if (c.route == MetaMulticast && d.offers != 0) d.offers = active;
        if (c.flow != MetaMerge && c.flow != MetaContexts)
            for (Integer i = 1; i < valueOf(NUM_PORTS); i = i + 1)
                d.results[i] = d.results[0];
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            d.results[i].st = metaStop(c.stop_op, d.results[i].st, c.rank);
    end
    return d;
endfunction
