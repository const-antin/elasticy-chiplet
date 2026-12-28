import Parameters::*;
import Vector::*;
import MetaInstructions::*;
import MetaControlTypes::*;

// Balanced priority encoder; callers check x != 0 first.
function UInt#(8) metaComplexFirstBit(Bit#(256) x);
    UInt#(8) pos = 0;
    Bit#(128) half=x[127:0]!=0?x[127:0]:x[255:128];
    if(x[127:0]==0) pos=128;
    Bit#(64) a=half[63:0]!=0?half[63:0]:half[127:64];
    if(half[63:0]==0) pos=pos+64;
    Bit#(32) b = a[31:0] != 0 ? a[31:0] : a[63:32];
    if (a[31:0] == 0) pos = pos + 32;
    Bit#(16) c = b[15:0] != 0 ? b[15:0] : b[31:16];
    if (b[15:0] == 0) pos = pos + 16;
    Bit#(8) e = c[7:0] != 0 ? c[7:0] : c[15:8];
    if (c[7:0] == 0) pos = pos + 8;
    Bit#(4) f = e[3:0] != 0 ? e[3:0] : e[7:4];
    if (e[3:0] == 0) pos = pos + 4;
    Bit#(2) g = f[1:0] != 0 ? f[1:0] : f[3:2];
    if (f[1:0] == 0) pos = pos + 2;
    if (g[0] == 0) pos = pos + 1;
    return pos;
endfunction

// Narrow-only control. All payload references remain logical input ports.
function MetaDecision metaComplexControl(MetaInstruction c, MetaState s,
                                        Vector#(NUM_PORTS, MetaHeader) h);
    MetaDecision d = emptyMetaDecision(s);
    Bit#(NUM_PORTS) outputs = metaEnabled(c.outputs);
    case (c.flow)
        // r0: chunk count; r1: pads remaining; phase1: padding.
        // The closing real input stays upstream through its padding walk.
        MetaChunk: begin
            if (h[0].valid && h[0].end_token) begin
                d = metaEndDecision(s, outputs, h[0].id);
                d.consume = 1;
            end else if (h[0].valid && h[0].data_token) begin
                d.results[0] = metaForward(h[0], 0);
                d.valid = True; d.offers = 1;
                if (c.parameters[1] == 0) begin
                    if (s.phase == 1) begin
                        d.valid = c.pad_enabled;
                        d.offers = c.pad_enabled ? 1 : 0;
                        d.results[0].payload = MetaFillPayload;
                        d.results[0].st = s.r[1] == 1 ? s.saved_st : 0;
                        d.results[0].tst = 0;
                        d.next_state.r[1] = s.r[1] - 1;
                        if (s.r[1] == 1) begin
                            d.consume = 1; d.next_state.phase = 0;
                        end
                    end else begin
                        UInt#(32) count = s.r[0] + 1;
                        if (count == c.parameters[0]) begin
                            d.results[0].st = h[0].st + 1;
                            d.next_state.r[0] = 0; d.consume = 1;
                        end else if (h[0].st == 0) begin
                            d.next_state.r[0] = count; d.consume = 1;
                        end else begin
                            d.results[0].st = 0;
                            d.next_state.phase = 1;
                            d.next_state.r[0] = 0;
                            d.next_state.r[1] = c.parameters[0] - count;
                            d.next_state.saved_st = h[0].st + 1;
                        end
                    end
                end else begin
                    d.consume = 1;
                    if (h[0].st != 0 && extend(h[0].st) >= c.parameters[1]) begin
                        if (s.r[0] + 1 == c.parameters[0]) begin
                            d.next_state.r[0] = 0;
                            d.results[0].st = h[0].st + 1;
                        end else d.next_state.r[0] = s.r[0] + 1;
                    end
                end
            end
        end
        // r0: chunk, r1: row, r2: column; saved_st: last real st.
        // phase1: closing data padding; phase2: End-triggered padding.
        // End stays upstream, removing any need for a buffered message.
        MetaGridChunk: begin
            Bool origin = s.r[0] == 0 && s.r[1] == 0 && s.r[2] == 0;
            Bool col_last = s.r[2] + 1 == c.parameters[1];
            Bool row_last = s.r[1] + 1 == c.parameters[2];
            Bool last = col_last && row_last && s.r[0] + 1 == c.parameters[0];
            Bool closing_end = h[0].valid && h[0].end_token;
            Bool padding = s.phase != 0 || (closing_end && !origin && !last);
            if (h[0].valid && padding) begin
                if (c.pad_enabled) begin
                    d.valid = True; d.offers = 1;
                    d.results[0] = metaForward(h[0], 0);
                    d.results[0].payload = MetaFillPayload;
                    d.results[0].tst = 0;
                    d.results[0].st = last ? (closing_end ? s.saved_st + 1 : h[0].st + 1)
                                                       : (col_last ? (row_last ? 2 : 1) : 0);
                    d.next_state.phase = closing_end ? 2 : 1;
                    if (last) begin
                        d.next_state.r[0] = 0; d.next_state.r[1] = 0; d.next_state.r[2] = 0;
                        d.next_state.phase = 0;
                        if (!closing_end) begin
                            d.consume = 1; d.next_state.saved_st = h[0].st;
                        end
                    end else if (!col_last) d.next_state.r[2] = s.r[2] + 1;
                    else begin
                        d.next_state.r[2] = 0;
                        d.next_state.r[1] = row_last ? 0 : s.r[1] + 1;
                        if (row_last) d.next_state.r[0] = s.r[0] + 1;
                    end
                end
            end else if (closing_end) begin
                d = metaEndDecision(s, outputs, h[0].id); d.consume = 1;
            end else if (h[0].valid && h[0].data_token) begin
                d.valid = True; d.offers = 1; d.consume = 1;
                d.results[0] = metaForward(h[0], 0); d.results[0].tst = 0;
                d.next_state.saved_st = h[0].st;
                if (h[0].st <= 1) begin
                    d.next_state.r[2] = col_last ? 0 : s.r[2] + 1;
                    if (h[0].st == 1) d.next_state.r[1] = s.r[1] + 1;
                end else if (h[0].st == 2) begin
                    d.next_state.r[1] = 0; d.next_state.r[2] = 0;
                    d.next_state.r[0] = metaWrap(s.r[0], c.parameters[0]);
                    if (s.r[0] + 1 == c.parameters[0]) d.results[0].st = 3;
                // A real closing tile occupies the origin; it is not an
                // empty boundary. Only the last grid position needs no pad.
                end else if (last) begin
                    d.results[0].st = h[0].st + 1;
                    d.next_state.r[0] = 0; d.next_state.r[1] = 0; d.next_state.r[2] = 0;
                end else begin
                    d.consume = 0; d.results[0].st = 2; d.next_state.phase = 1;
                    if (!col_last) d.next_state.r[2] = s.r[2] + 1;
                    else begin
                        d.next_state.r[2] = 0;
                        d.next_state.r[1] = row_last ? 0 : s.r[1] + 1;
                        if (row_last) d.next_state.r[0] = s.r[0] + 1;
                    end
                end
            end
        end
        // mask: selector bits not yet visited; locked/r0: draining port;
        // saved_st: boundary promotion. Fresh selectors and first data can
        // commit together; selecting a bit never requires a pipeline bubble.
        MetaGather: begin
            MetaState w = s;
            if (!w.locked && w.mask == 0 && h[0].valid && h[0].data_token && h[0].tile_payload) begin
                w.mask = h[0].selector;
                w.saved_st = h[0].st - c.rank + 1;
                d.idle_consume = 1;
            end
            // Mask foreign/ended buckets in parallel, then priority-encode
            // with a balanced tree rather than a 128-deep recurrence.
            if (!w.locked) begin
                Bit#(256) local_mask = 0;
                for (Integer bit_idx = 0; bit_idx < 256; bit_idx = bit_idx + 1) begin
                    Bool eligible = False;
                    for (Integer b = 0; b < valueOf(NUM_PORTS)-1; b = b + 1) begin
                        UInt#(32) lo = b == 0 ? c.parameters[0] : c.parameters[b+2];
                        UInt#(32) hi = fromInteger(b+1) == c.parameters[2] ? c.parameters[1] : c.parameters[b+3]-1;
                        eligible = eligible || (fromInteger(b) < c.parameters[2] &&
                            fromInteger(bit_idx) >= lo && fromInteger(bit_idx) <= hi &&
                            fromInteger(bit_idx) >= c.parameters[0] && fromInteger(bit_idx) <= c.parameters[1] &&
                            w.ended[b+1] == 0);
                    end
                    local_mask[bit_idx] = pack(eligible);
                end
                w.mask = w.mask & local_mask;
                if (w.mask != 0) begin
                    UInt#(32) pos = extend(metaComplexFirstBit(w.mask));
                    w.mask = w.mask & ~(1 << pos);
                    for (Integer b = 0; b < valueOf(NUM_PORTS)-1; b = b + 1) begin
                        UInt#(32) lo = b == 0 ? c.parameters[0] : c.parameters[b+2];
                        UInt#(32) hi = fromInteger(b+1) == c.parameters[2] ? c.parameters[1] : c.parameters[b+3]-1;
                        if (!w.locked && fromInteger(b) < c.parameters[2] && pos >= lo && pos <= hi && w.ended[b+1] == 0) begin
                            w.locked = True; w.r[0] = fromInteger(b+1);
                        end
                    end
                end
            end
            d.idle_state = w; d.next_state = w;
            if (w.locked) begin
                LocalPortID p = truncate(w.r[0]);
                if (h[p].valid && h[p].data_token) begin
                    d.valid = True; d.offers = 1; d.consume = metaLane(p);
                    d.results[0] = metaForward(h[p], p);
                    if (h[p].st >= c.rank) begin
                        // Match DFSIM: child merges may already promote st.
                        // Normalize every expert boundary, then close this
                        // selector group only after its last local expert.
                        d.results[0].st = c.rank + (w.mask == 0 ? w.saved_st : 0);
                        d.next_state.locked = False;
                    end
                end else if (h[p].valid && h[p].end_token) begin
                    d.idle_consume = d.idle_consume | metaLane(p);
                    d.idle_state.locked = False; d.idle_state.ended[p] = 1;
                    d.next_state = d.idle_state;
                end
            end else if (w.mask == 0 && d.idle_consume == 0 && h[0].valid && h[0].end_token) begin
                d.idle_consume[0] = 1;
                d.idle_state.ended[0] = 1;
                d.idle_state.saved_id = h[0].id;
                d.next_state = d.idle_state;
            end
            // Match DFSIM Reassemble: trailing Ends belong to every data
            // lane, even lanes the final selector did not select. Consume
            // only Ends, independently of a different lane's output ack.
            // Preserve closure in both states so a stalled/accepted payload
            // cannot overwrite an unrelated input's End in this cycle.
            Bit#(NUM_PORTS) enabled = metaEnabled(c.inputs);
            for (Integer p = 1; p < valueOf(NUM_PORTS); p = p + 1) begin
                if (enabled[p] == 1 && h[p].valid && h[p].end_token) begin
                    d.idle_consume[p] = 1;
                    d.idle_state.ended[p] = 1;
                    d.next_state.ended[p] = 1;
                end
            end
            if (!d.valid && !d.idle_state.locked && d.idle_state.mask == 0
                && (d.idle_state.ended & enabled) == enabled) begin
                MetaDecision terminal_decision = metaEndDecision(d.idle_state, outputs, d.idle_state.saved_id);
                terminal_decision.idle_consume = d.idle_consume;
                d = terminal_decision;
            end
        end
        // r0: round-robin priority; r1: selected data lane; locked: block
        // in progress; phase1: frozen arbitration for a stalled first flit.
        MetaMerge: begin
            LocalPortID preferred = truncate(s.r[0]);
            LocalPortID p = truncate(s.r[1]);
            Bool chosen = s.locked || s.phase == 1;
            if (!chosen) begin
                if (h[preferred].valid && s.ended[preferred] == 0) begin p = preferred; chosen = True; end
                else if (h[1-preferred].valid && s.ended[1-preferred] == 0) begin p = 1-preferred; chosen = True; end
            end
            if (chosen && h[p].valid) begin
                d.idle_state.r[1] = extend(p); d.idle_state.phase = 1;
                d.next_state = d.idle_state;
                if (h[p].end_token) begin
                    d.valid = True; d.consume = metaLane(p);
                    d.next_state.ended[p] = 1;
                    d.next_state.locked = False; d.next_state.phase = 0;
                    d.next_state.r[0] = s.r[0] == 0 ? 1 : 0;
                    if (s.ended[1-p] == 1) begin
                        d.terminal = True; d.offers = outputs;
                        for (Integer k = 0; k < valueOf(NUM_PORTS); k = k + 1) begin
                            d.results[k].payload = MetaEndPayload; d.results[k].id = h[p].id;
                        end
                    end
                end else if (h[p].data_token) begin
                    Bool first = !s.locked;
                    Bit#(32) selector_ports = pack(c.parameters[2]);
                    Bool needs_selector = first && selector_ports[p] == 1;
                    LocalPortID sel = p + 2;
                    if (!needs_selector || h[sel].valid) begin
                        d.valid = True; d.offers = first ? outputs : (outputs & 1);
                        d.consume = metaLane(p) | (needs_selector ? metaLane(sel) : 0);
                        d.results[0] = metaForward(h[p], p);
                        d.results[1] = metaForward(h[p], p);
                        d.results[1].payload = MetaSelectorPayload;
                        d.results[1].value = needs_selector && h[sel].data_token && h[sel].tile_payload
                                                ? h[sel].selector : (1 << c.parameters[p]);
                        d.results[1].st = 0; d.results[1].tst = 0;
                        d.next_state.phase = 0;
                        d.next_state.locked = h[p].st < c.rank;
                        if (h[p].st >= c.rank) d.next_state.r[0] = s.r[0] == 0 ? 1 : 0;
                    end
                end
            end
        end
        // r0: shared step; r1: shared trip count; r2: output context;
        // r3: feedback context; r4: linear output index; contexts: discard bits.
        // locked freezes an offered emission against newly arriving discards.
        MetaContexts: begin
            MetaState w = s;
            UInt#(32) count = c.parameters[0] == 0 ? 1 : c.parameters[0];
            Bool emit_final = c.parameters[4] == 1 && outputs[1] == 1;
            UInt#(32) stop_rank = c.parameters[5];
            for (Integer k = 0; k < 3; k = k + 1) begin
                if (h[k].valid && h[k].end_token) begin
                    d.idle_consume[k] = 1; w.ended[k] = 1;
                end
            end
            if (stop_rank != 0) begin
                // Stop-token-triggered zero-padding Reduce/Scan mode (no ctr_max!):
                // r0: primary emission index in current sequence (0, 1, ...)
                // r2: fb_finals_left (min(N * S_f, count) from prior sequence)
                // r3: empty_finals_left (count - min(N * S_f, count) when emit_final && N < C)
                // Lane 2 (h[2]) carries a lockstep stop-token tap of the input stream;
                // a sequence closes whenever `h[2].st >= stop_rank`.
                // When emit_final == True (Reduce): lane 1 emits fb_finals_left feedback
                // finals first, then empty_finals_left neutral fills (dual-issued with lane 0).
                // When emit_final == False (Scan): fb_finals_left is discarded via idle_consume,
                // and optional lane 1 emits per-step index r0 in lockstep with lane 0.
                Bool emitted_final = False;
                Bool final_used_fb = False;
                MetaState idle_w = w;
                if (s.r[2] > 0 && h[1].valid && h[1].data_token) begin
                    if (emit_final) begin
                        d.valid = True;
                        d.offers = 2;
                        d.consume = 2;
                        d.results[1] = metaForward(h[1], 1);
                        d.idle_state = idle_w;
                        d.idle_state.locked = True;
                        w.r[2] = s.r[2] - 1;
                        d.next_state = w;
                        d.next_state.locked = False;
                        emitted_final = True;
                        final_used_fb = True;
                    end else if (!s.locked) begin
                        d.idle_consume[1] = 1;
                        w.r[2] = s.r[2] - 1;
                        idle_w.r[2] = w.r[2];
                        final_used_fb = True;
                    end
                end else if (emit_final && s.r[2] == 0 && s.r[3] > 0) begin
                    d.valid = True;
                    d.offers = 2;
                    d.consume = 0;
                    d.results[1].payload = MetaFillPayload;
                    d.results[1].id = s.saved_id;
                    d.results[1].st = c.initial_st;
                    d.results[1].tst = c.initial_tst;
                    d.idle_state = idle_w;
                    d.idle_state.locked = True;
                    w.r[3] = s.r[3] - 1;
                    d.next_state = w;
                    d.next_state.locked = False;
                    emitted_final = True;
                end
                if (!d.valid) begin
                    d.idle_state = idle_w;
                    d.next_state = w;
                end
                Bool finals_clear = w.r[2] == 0 && w.r[3] == 0;
                Bool in_init = s.r[0] < count;
                Bool last = zeroExtend(h[2].st) >= stop_rank;
                Bool lane0_ready = h[2].valid && h[2].data_token
                    && (!last || finals_clear)
                    && (in_init || (w.r[2] == 0 && !final_used_fb && h[1].valid && h[1].data_token));
                if (lane0_ready) begin
                    d.valid = True;
                    d.offers = emitted_final ? 3 : (emit_final ? 1 : outputs);
                    Bit#(NUM_PORTS) lane0_consume = in_init ? 4 : 6;
                    d.consume = (emitted_final && final_used_fb ? 2 : 0) | lane0_consume;
                    if (in_init) begin
                        d.results[0].payload = MetaFillPayload;
                        d.results[0].id = s.saved_id;
                        d.results[0].st = c.initial_st;
                        d.results[0].tst = c.initial_tst;
                    end else begin
                        d.results[0] = metaForward(h[1], 1);
                    end
                    if (!emit_final) begin
                        d.results[1] = d.results[0];
                        d.results[1].payload = MetaIntegerPayload;
                        UInt#(16) index_value = truncate(s.r[0]);
                        d.results[1].value = zeroExtend(pack(index_value));
                    end
                    d.idle_state = idle_w;
                    d.idle_state.locked = True;
                    d.next_state = w;
                    d.next_state.locked = False;
                    if (last) begin
                        UInt#(32) next_pos = s.r[0] + 1;
                        UInt#(32) fb_finals = next_pos < count ? next_pos : count;
                        d.next_state.r[0] = 0;
                        d.next_state.r[2] = fb_finals;
                        d.next_state.r[3] = emit_final ? (count - fb_finals) : 0;
                    end else begin
                        d.next_state.r[0] = s.r[0] + 1;
                    end
                end
                if (!d.valid && !s.locked && w.ended[2] == 1 && s.r[0] == 0 && w.r[2] == 0 && w.r[3] == 0) begin
                    MetaDecision terminal_decision = metaEndDecision(w, outputs, s.saved_id);
                    terminal_decision.idle_consume = d.idle_consume;
                    terminal_decision.idle_state = d.idle_state;
                    d = terminal_decision;
                end
            end else begin
            UInt#(8) outc = truncate(s.r[2]);
            UInt#(8) fbc = truncate(s.r[3]);
            Bool discarded = False;
            Bool emitted_final = False;
            // A stalled final is itself a pending offer. Rebuild it on
            // every cycle until all offered lanes acknowledge. UnifiedMeta
            // suppresses lanes already taken and holds the feedback head.
            // A plain Scan still locks out unrelated discards on a stall.
            Bool awaiting_discard = (!s.locked || emit_final) && s.contexts[fbc] == 1;
            if (awaiting_discard && h[1].valid && h[1].data_token) begin
                if (emit_final) begin
                    // t_st-free Reduce mode: emit the final feedback tile on
                    // output lane 1 instead of discarding it. Disjoint from
                    // step-0 emission on lane 0, so both may retire in 1 cycle!
                    // Keep `d.idle_state` unchanged on `contexts`/`r[3]` so
                    // backpressure cannot drop the final before commit.
                    d.valid = True;
                    d.offers = 2;
                    d.consume = 2;
                    d.results[1] = metaForward(h[1], 1);
                    d.idle_state = w;
                    d.idle_state.locked = True;
                    w.contexts[fbc] = 0;
                    w.r[3] = metaWrap(s.r[3], count);
                    d.next_state = w;
                    d.next_state.locked = False;
                    discarded = True;
                    emitted_final = True;
                end else begin
                    d.idle_consume[1] = 1;
                    w.contexts[fbc] = 0;
                    w.r[3] = metaWrap(s.r[3], count);
                    discarded = True;
                end
            end
            if (!d.valid) begin
                d.idle_state = w; d.next_state = w;
            end
            // A stale feedback discard/emit_final (input 1 -> lane 1) and the
            // next initial emission (inputs 0,2 -> lane 0) use disjoint inputs
            // and outputs. Retire both in one cycle to achieve II=1.000!
            if ((!awaiting_discard || discarded) && w.contexts[outc] == 0) begin
                Bool initial_step = s.r[0] == 0;
                Bool ready = initial_step ? (h[0].valid && h[0].data_token && h[2].valid && h[2].data_token && h[2].tile_payload)
                                         : (!discarded && fbc == outc && h[1].valid && h[1].data_token);
                if (ready) begin
                    UInt#(16) input_max = truncate(h[2].low);
                    UInt#(32) mx = initial_step ? zeroExtend(input_max) : s.r[1];
                    Bool last = s.r[0] + 1 == mx;
                    d.valid = True;
                    d.offers = emitted_final ? 3 : (emit_final ? 1 : outputs);
                    d.consume = emitted_final ? (5 | 2) : (initial_step ? 5 : 2);
                    d.results[0] = metaForward(h[1], 1);
                    if (initial_step) begin
                        d.results[0].payload = MetaFillPayload;
                        d.results[0].id = s.saved_id;
                        d.results[0].st = c.initial_st;
                        d.results[0].tst = c.initial_tst;
                    end
                    if (!emitted_final) begin
                        d.results[1] = d.results[0];
                        d.results[1].payload = MetaIntegerPayload;
                        UInt#(16) index_value = truncate(s.r[4]);
                        d.results[1].value = zeroExtend(pack(index_value));
                        d.next_state.r[4] = last && s.r[2] + 1 == count ? 0 : zeroExtend(index_value + 1);
                    end
                    d.idle_state.locked = True;
                    d.next_state.locked = False;
                    d.next_state.contexts[outc] = pack(last);
                    d.next_state.r[1] = mx;
                    d.next_state.r[2] = metaWrap(s.r[2], count);
                    if (s.r[2] + 1 == count) d.next_state.r[0] = last ? 0 : s.r[0] + 1;
                    if (!initial_step) d.next_state.r[3] = metaWrap(s.r[3], count);
                end
            end
            if (!d.valid && !s.locked && w.ended[0] == 1 && s.r[0] == 0 && s.contexts == 0) begin
                MetaDecision terminal_decision = metaEndDecision(w, outputs, s.saved_id);
                terminal_decision.idle_consume = d.idle_consume;
                terminal_decision.idle_state = d.idle_state;
                d = terminal_decision;
            end
            end
        end
        default: d = emptyMetaDecision(s);
    endcase
    return d;
endfunction
