package HybridVCProtocol;
import RWire::*;

// Sequence numbers remain wide; lifetime identities and credits do not.
typedef UInt#(64) HybridCounter;
typedef UInt#(4) HybridGeneration;
typedef UInt#(4) HybridAttempt;
typedef UInt#(1) HybridMode;
typedef 24 HybridMaxE2ECredits;
typedef UInt#(5) HybridCredit;
typedef enum { HClosed, HOpening, HE2E, HPrivate, HFence, HClosing }
    HybridSourceState deriving (Bits, Eq, FShow);

interface HybridSource;
    method Action open(HybridGeneration generation);
    method Action mode_ready(HybridGeneration generation, Bool private_mode);
    method Action endpoint_ready(HybridGeneration generation);
    method Action grant(HybridGeneration generation, HybridMode mode, HybridCredit returned_slots);
    method Bool can_send;
    method Action admit(Bool end_token);
    method Action upgrade_ready(HybridGeneration generation, HybridMode mode);
    method Action fence_ack(HybridGeneration generation, HybridMode old_mode);
    method Action close;
    method Action close_ack(HybridGeneration generation, HybridMode mode);
    method Bool idle;
    method Bool is_private;
    method Bool fencing;
    method Bool closing;
    method HybridMode epoch;
    method HybridCounter boundary;
    method HybridGeneration generation;
endinterface

module mkHybridSource(HybridSource);
    Reg#(HybridSourceState) state <- mkReg(HClosed);
    Reg#(Bool) endpoint_is_ready <- mkReg(False);
    Reg#(Bool) private_path <- mkReg(False);
    Reg#(HybridGeneration) gen <- mkReg(0);
    Reg#(HybridMode) mode_epoch <- mkReg(0);
    Reg#(HybridCounter) admitted <- mkReg(0);
    Reg#(HybridCredit) credits <- mkReg(0);
    RWire#(HybridCredit) grant_received <- mkRWire;
    PulseWire credit_spent <- mkPulseWire;
    PulseWire opened <- mkPulseWire;

    // Single writer merges one send and one exactly-once return. Admission
    // reads beginning-of-cycle balance; receiving a grant never blocks a send.
    (* fire_when_enabled, no_implicit_conditions *)
    rule update_credits;
        if (opened) credits <= 0;
        else begin
            UInt#(6) balance = zeroExtend(credits);
            if (credit_spent) balance = balance - 1;
            if (grant_received.wget matches tagged Valid .n)
                balance = balance + zeroExtend(n);
            if (balance > fromInteger(valueOf(HybridMaxE2ECredits))) begin
                $display("FATAL hybrid credit balance overflow/duplicate return"); $finish(1);
            end else credits <= truncate(balance);
        end
    endrule

    Bool eligible = endpoint_is_ready &&
        (state == HPrivate || (state == HE2E && credits != 0));

    method Action open(HybridGeneration next_gen) if (state == HClosed);
        // close_ack is issued only after ordered data drain, waiter/control
        // retirement, and acknowledged route cleanup. Wrapping then is safe.
        if (next_gen != gen + 1) begin
            $display("FATAL hybrid connection generation not next retired identity"); $finish(1);
        end else begin
            gen <= next_gen;
            state <= HOpening;
            endpoint_is_ready <= False;
            private_path <= False;
            mode_epoch <= 0;
            admitted <= 0;
            opened.send;
        end
    endmethod
    method Action mode_ready(HybridGeneration g, Bool private_mode);
        if (g == gen && state == HOpening) begin
            state <= private_mode ? HPrivate : HE2E;
            private_path <= private_mode;
        end
    endmethod
    method Action endpoint_ready(HybridGeneration g);
        if (g == gen && state != HClosed && state != HClosing)
            endpoint_is_ready <= True;
    endmethod
    method Action grant(HybridGeneration g, HybridMode e, HybridCredit n);
        if (g == gen && e == mode_epoch &&
            (state == HOpening || state == HE2E || state == HFence)) begin
            if (n == 0 || n > fromInteger(valueOf(HybridMaxE2ECredits))) begin
                $display("FATAL hybrid invalid credit return"); $finish(1);
            end else grant_received.wset(n);
        end
    endmethod
    method Bool can_send = eligible;
    method Action admit(Bool end_token) if (eligible);
        if (admitted == maxBound) begin
            $display("FATAL hybrid sequence overflow"); $finish(1);
        end else begin
            admitted <= admitted + 1;
            if (state == HE2E) credit_spent.send;
            if (end_token) state <= HClosing;
        end
    endmethod
    method Action upgrade_ready(HybridGeneration g, HybridMode e);
        if (g == gen && e == mode_epoch && state == HE2E) state <= HFence;
    endmethod
    method Action fence_ack(HybridGeneration g, HybridMode e);
        if (state == HFence && g == gen && e == mode_epoch) begin
            state <= HPrivate;
            private_path <= True;
            mode_epoch <= 1;
        end
    endmethod
    method Action close if (state == HE2E || state == HPrivate);
        state <= HClosing;
    endmethod
    method Action close_ack(HybridGeneration g, HybridMode e);
        if (state == HClosing && g == gen && e == mode_epoch)
            state <= HClosed;
    endmethod
    method Bool idle = state == HClosed;
    method Bool is_private = private_path;
    method Bool fencing = state == HFence;
    method Bool closing = state == HClosing;
    method HybridMode epoch = mode_epoch;
    method HybridCounter boundary = admitted;
    method HybridGeneration generation = gen;
endmodule

interface HybridLocalCredits#(numeric type capacity);
    method Action allocate(HybridCounter allocation_epoch);
    method Action spend;
    method Action give_back(HybridCounter allocation_epoch);
    method Action free_vc(HybridCounter allocation_epoch, Bool data_empty);
    method Bool available;
    method UInt#(TLog#(TAdd#(capacity, 1))) count;
endinterface

module mkHybridLocalCredits(HybridLocalCredits#(capacity))
    provisos (Add#(1, spare, capacity));
    Reg#(Bool) owned <- mkReg(False);
    Reg#(HybridCounter) active_epoch <- mkReg(0);
    Reg#(UInt#(TLog#(TAdd#(capacity, 1)))) credits
        <- mkReg(fromInteger(valueOf(capacity)));
    PulseWire spent <- mkPulseWire;
    RWire#(HybridCounter) returned <- mkRWire;
    rule update_credits (owned);
        Bool valid_return = False;
        if (returned.wget matches tagged Valid .e)
            valid_return = e == active_epoch;
        if (valid_return && credits == fromInteger(valueOf(capacity))) begin
            $display("FATAL hybrid duplicate local credit"); $finish(1);
        end else if (valid_return && !spent) credits <= credits + 1;
        else if (!valid_return && spent) credits <= credits - 1;
    endrule
    method Action allocate(HybridCounter e) if (!owned);
        if (e <= active_epoch) begin
            $display("FATAL hybrid allocation epoch reused"); $finish(1);
        end else begin
            owned <= True;
            active_epoch <= e;
            credits <= fromInteger(valueOf(capacity));
        end
    endmethod
    // Independent pulses merge both events into one counter update, allowing
    // return and consume in either one atomic rule or independent link rules.
    // Readiness uses beginning-of-cycle credits: an exhausted link restarts
    // next cycle after return. Capacity >= 2 can then sustain one flit/cycle;
    // capacity 1 alternates spend/return. No combinational return bypass.
    method Action spend if (owned && credits > 0);
        spent.send;
    endmethod
    method Action give_back(HybridCounter e);
        returned.wset(e);
    endmethod
    method Action free_vc(HybridCounter e, Bool data_empty);
        if (owned && e == active_epoch) begin
            if (!data_empty) begin
                $display("FATAL hybrid release of occupied VC"); $finish(1);
            end else owned <= False;
        end
    endmethod
    method Bool available = owned && credits > 0;
    method UInt#(TLog#(TAdd#(capacity, 1))) count = credits;
endmodule
interface HybridDestination#(type key_t, numeric type capacity);
    method Action open(key_t key, Bool private_mode,
        UInt#(TLog#(TAdd#(capacity, 1))) window);
    method Bool can_arrive(Bool private_mode);
    method Action arrive(key_t key, HybridMode mode,
        HybridCounter sequence_number, Bool private_mode);
    method Action retire;
    // Called only by ordered in-band marker delivery, not a control packet.
    method Action fence(key_t key, HybridMode mode);
    method Bool fence_ready;
    method Action ack_fence;
    method Action close(key_t key, HybridMode mode);
    method Bool close_ready;
    method Action ack_close;
    method Bool reusable;
    method UInt#(TLog#(TAdd#(capacity, 1))) occupied;
    method UInt#(TLog#(TAdd#(capacity, 1))) reserved;
    method HybridCredit grant_pending;
    method Action grant_sent(HybridCredit count);
endinterface

// The reserved count includes issued credits and returns pending publication.
// A return is removed only when its message is successfully enqueued. Thus
// control backpressure cannot lose or duplicate a credit.
module mkHybridDestination(HybridDestination#(key_t, capacity))
    provisos (Bits#(key_t, key_sz), Eq#(key_t), Add#(1, spare, capacity),
              Add#(TLog#(TAdd#(capacity, 1)), pad, 64));
    Reg#(Bool) live <- mkReg(False);
    Reg#(Bool) private_mode <- mkReg(False);
    Reg#(key_t) active_key <- mkRegU;
    Reg#(HybridMode) mode_epoch <- mkReg(0);
    Reg#(HybridCounter) received <- mkReg(0);
    Reg#(HybridCredit) pending_grant <- mkReg(0);
    Reg#(UInt#(TLog#(TAdd#(capacity, 1)))) q <- mkReg(0);
    Reg#(UInt#(TLog#(TAdd#(capacity, 1)))) r <- mkReg(0);
    Reg#(UInt#(TLog#(TAdd#(capacity, 1)))) window <- mkReg(0);
    Reg#(Bool) fence_seen <- mkReg(False);
    Reg#(Bool) close_seen <- mkReg(False);
    PulseWire arrived <- mkPulseWire;
    PulseWire arrived_e2e <- mkPulseWire;
    PulseWire retired <- mkPulseWire;
    PulseWire finish_fence <- mkPulseWire;
    PulseWire finish_close <- mkPulseWire;
    PulseWire fence_event <- mkPulseWire;
    PulseWire close_event <- mkPulseWire;
    RWire#(HybridCredit) published_grant <- mkRWire;

    rule account (live || q > 0);
        let next_q = q + (arrived ? 1 : 0) - (retired ? 1 : 0);
        let next_r = r - (arrived_e2e ? 1 : 0);
        UInt#(64) pending = zeroExtend(pending_grant);
        if (published_grant.wget matches tagged Valid .n) begin
            if (n == 0 || n > pending_grant) begin
                $display("FATAL hybrid credit publication without pending return"); $finish(1);
            end
            pending = pending - zeroExtend(n);
        end
        Bool next_fence_seen = fence_seen || fence_event;
        if (close_event) close_seen <= True;
        if (fence_event && close_event) begin
            $display("FATAL hybrid simultaneous drain markers"); $finish(1);
        end
        if (finish_fence || finish_close) begin
            next_r = 0;
            pending = 0;
            if (finish_close) live <= False;
            else begin
                private_mode <= True;
                mode_epoch <= 1;
                next_fence_seen = False;
            end
        end else if (live && !private_mode && !fence_seen && !close_seen &&
                     !fence_event && !close_event) begin
            let used = next_q + next_r;
            let extra = window > used ? window - used : 0;
            pending = pending + zeroExtend(extra);
            next_r = next_r + extra;
        end
        UInt#(64) used_total = zeroExtend(next_q) + zeroExtend(next_r);
        if (pending > fromInteger(valueOf(HybridMaxE2ECredits)) || used_total > fromInteger(valueOf(capacity))) begin
            $display("FATAL hybrid destination credit/occupancy overflow"); $finish(1);
        end
        fence_seen <= next_fence_seen;
        pending_grant <= truncate(pending);
        q <= next_q;
        r <= next_r;
        received <= received + (arrived ? 1 : 0);
    endrule

    function Bool space(Bool p) = live && p == private_mode && !fence_seen && !close_seen &&
        (p ? q + r < fromInteger(valueOf(capacity)) : r > 0);

    method Action open(key_t k, Bool p,
        UInt#(TLog#(TAdd#(capacity, 1))) w) if (!live && q == 0);
        UInt#(64) wide_window = zeroExtend(w);
        if (w > fromInteger(valueOf(capacity)) || wide_window > fromInteger(valueOf(HybridMaxE2ECredits))) begin
            $display("FATAL hybrid destination window exceeds credit bound"); $finish(1);
        end else begin
            live <= True;
            active_key <= k;
            private_mode <= p;
            mode_epoch <= 0;
            received <= 0;
            pending_grant <= 0;
            r <= 0;
            window <= w;
            fence_seen <= False;
            close_seen <= False;
        end
    endmethod
    method Bool can_arrive(Bool p) = space(p);
    method Action arrive(key_t k, HybridMode e, HybridCounter sequence_number, Bool p)
        if (live && q < fromInteger(valueOf(capacity)));
        if (!space(p) || k != active_key || e != mode_epoch ||
            sequence_number != received || received == maxBound) begin
            $display("FATAL hybrid stale, reordered or unadmitted arrival"); $finish(1);
        end else begin
            arrived.send;
            if (!p) arrived_e2e.send;
        end
    endmethod
    method Action retire if (q > 0); retired.send; endmethod
    method Action fence(key_t k, HybridMode e);
        if (live && k == active_key && e == mode_epoch && !private_mode && !close_seen)
            fence_event.send;
        else begin $display("FATAL hybrid invalid fence marker"); $finish(1); end
    endmethod
    method Bool fence_ready = live && fence_seen;
    method Action ack_fence if (live && fence_seen); finish_fence.send; endmethod
    method Action close(key_t k, HybridMode e);
        if (live && k == active_key && e == mode_epoch && !fence_seen)
            close_event.send;
        else begin $display("FATAL hybrid invalid close marker"); $finish(1); end
    endmethod
    method Bool close_ready = live && close_seen;
    method Action ack_close if (live && close_seen); finish_close.send; endmethod
    method Bool reusable = !live && q == 0;
    method UInt#(TLog#(TAdd#(capacity, 1))) occupied = q;
    method UInt#(TLog#(TAdd#(capacity, 1))) reserved = r;
    method HybridCredit grant_pending = pending_grant;
    method Action grant_sent(HybridCredit n); published_grant.wset(n); endmethod
endmodule
endpackage
