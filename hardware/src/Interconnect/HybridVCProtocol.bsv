package HybridVCProtocol;
import RWire::*;

// Transport-only state: no compiler-facing configuration or ChannelMessage
// encoding is changed. Boundaries count admitted flits (zero denotes empty).
typedef UInt#(64) HybridCounter;
typedef enum { HClosed, HOpening, HE2E, HPrivate, HFence, HClosing }
    HybridSourceState deriving (Bits, Eq, FShow);

interface HybridSource;
    method Action open(HybridCounter generation);
    method Action mode_ready(HybridCounter generation, Bool private_mode);
    method Action endpoint_ready(HybridCounter generation);
    method Action grant(HybridCounter generation, HybridCounter mode_epoch, HybridCounter total);
    method Bool can_send;
    method Action admit(Bool end_token);
    method Action upgrade_ready(HybridCounter generation, HybridCounter mode_epoch);
    method Action fence_ack(HybridCounter generation, HybridCounter old_epoch,
                            HybridCounter arrived_count);
    method Action close;
    method Action close_ack(HybridCounter generation, HybridCounter mode_epoch,
                            HybridCounter arrived_count);
    method Bool idle;
    method Bool is_private;
    method Bool fencing;
    method Bool closing;
    method HybridCounter epoch;
    method HybridCounter boundary;
    method HybridCounter generation;
endinterface

module mkHybridSource(HybridSource);
    Reg#(HybridSourceState) state <- mkReg(HClosed);
    Reg#(Bool) endpoint_is_ready <- mkReg(False);
    Reg#(Bool) private_path <- mkReg(False);
    Reg#(HybridCounter) gen <- mkReg(0);
    Reg#(HybridCounter) mode_epoch <- mkReg(0);
    Reg#(HybridCounter) admitted <- mkReg(0);
    Reg#(HybridCounter) sent <- mkReg(0);
    Reg#(HybridCounter) granted <- mkReg(0);
    RWire#(HybridCounter) grant_received <- mkRWire;
    PulseWire opened <- mkPulseWire;

    // Retain grant updates independently of public admission/ready methods.
    // Direct writes from grant() and open() create a synthesized-method cycle
    // through the source pipeline dequeue and can_put, starving all grants.
    // Admission still sees the beginning-of-cycle total; no credit bypass or
    // extra payload storage is introduced.
    (* fire_when_enabled, no_implicit_conditions *)
    rule update_grant;
        if(opened) granted<=0;
        else if(grant_received.wget matches tagged Valid .total &&& total>granted)
            granted<=total;
    endrule

    Bool eligible = endpoint_is_ready &&
        (state == HPrivate || (state == HE2E && sent < granted));

    method Action open(HybridCounter next_gen) if (state == HClosed);
        if (next_gen <= gen) begin
            $display("FATAL hybrid connection generation reused"); $finish(1);
        end else begin
            gen <= next_gen;
            state <= HOpening;
            endpoint_is_ready <= False;
            private_path <= False;
            mode_epoch <= 0;
            admitted <= 0;
            sent <= 0;
            opened.send;
        end
    endmethod
    method Action mode_ready(HybridCounter g, Bool private_mode);
        if (g == gen && state == HOpening) begin
            state <= private_mode ? HPrivate : HE2E;
            private_path <= private_mode;
        end
    endmethod
    method Action endpoint_ready(HybridCounter g);
        if (g == gen && state != HClosed && state != HClosing)
            endpoint_is_ready <= True;
    endmethod
    method Action grant(HybridCounter g, HybridCounter e, HybridCounter total);
        if (g == gen && e == mode_epoch &&
            (state == HOpening || state == HE2E || state == HFence))
            grant_received.wset(total);
    endmethod
    method Bool can_send = eligible;
    method Action admit(Bool end_token) if (eligible);
        if (admitted == maxBound || (state == HE2E && sent == maxBound)) begin
            $display("FATAL hybrid sequence overflow"); $finish(1);
        end else begin
            admitted <= admitted + 1;
            if (state == HE2E) sent <= sent + 1;
            if (end_token) state <= HClosing;
        end
    endmethod
    method Action upgrade_ready(HybridCounter g, HybridCounter e);
        // Mutual exclusion with admit establishes an atomic admission boundary.
        if (g == gen && e == mode_epoch && state == HE2E) state <= HFence;
    endmethod
    method Action fence_ack(HybridCounter g, HybridCounter e, HybridCounter n);
        if (state == HFence && g == gen && e == mode_epoch && n == admitted) begin
            if (mode_epoch == maxBound) begin
                $display("FATAL hybrid mode epoch overflow"); $finish(1);
            end else begin
                state <= HPrivate;
                private_path <= True;
                mode_epoch <= mode_epoch + 1;
            end
        end
    endmethod
    method Action close if (state == HE2E || state == HPrivate);
        state <= HClosing;
    endmethod
    method Action close_ack(HybridCounter g, HybridCounter e, HybridCounter n);
        // Caller supplies this only after destination arrival AND allocation
        // cleanup. Old responses have no effect on a newer connection.
        if (state == HClosing && g == gen && e == mode_epoch && n == admitted)
            state <= HClosed;
    endmethod
    method Bool idle = state == HClosed;
    method Bool is_private = private_path;
    method Bool fencing = state == HFence;
    method Bool closing = state == HClosing;
    method HybridCounter epoch = mode_epoch;
    method HybridCounter boundary = admitted;
    method HybridCounter generation = gen;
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
    method Action arrive(key_t key, HybridCounter epoch,
        HybridCounter sequence_number, Bool private_mode);
    method Action retire;
    method Action fence(key_t key, HybridCounter epoch, HybridCounter boundary);
    method Bool fence_ready;
    method Action ack_fence;
    method Action close(key_t key, HybridCounter epoch, HybridCounter boundary);
    method Bool close_ready;
    method Action ack_close;
    method Bool reusable;
    method UInt#(TLog#(TAdd#(capacity, 1))) occupied;
    method UInt#(TLog#(TAdd#(capacity, 1))) reserved;
    method HybridCounter granted;
endinterface

// Queue accounting accompanies the existing payload FIFO; it does not allocate
// a second FIFO. Arrival and retirement are independent, merged once per cycle.
module mkHybridDestination(HybridDestination#(key_t, capacity))
    provisos (Bits#(key_t, key_sz), Eq#(key_t), Add#(1, spare, capacity),
              Add#(TLog#(TAdd#(capacity, 1)), pad, 64));
    Reg#(Bool) live <- mkReg(False);
    Reg#(Bool) private_mode <- mkReg(False);
    Reg#(key_t) active_key <- mkRegU;
    Reg#(HybridCounter) mode_epoch <- mkReg(0);
    Reg#(HybridCounter) received <- mkReg(0);
    Reg#(HybridCounter) total_granted <- mkReg(0);
    Reg#(UInt#(TLog#(TAdd#(capacity, 1)))) q <- mkReg(0);
    Reg#(UInt#(TLog#(TAdd#(capacity, 1)))) r <- mkReg(0);
    Reg#(UInt#(TLog#(TAdd#(capacity, 1)))) window <- mkReg(0);
    Reg#(Bool) fence_seen <- mkReg(False);
    Reg#(Bool) close_seen <- mkReg(False);
    Reg#(HybridCounter) fence_count <- mkReg(0);
    Reg#(HybridCounter) close_count <- mkReg(0);
    PulseWire arrived <- mkPulseWire;
    PulseWire arrived_e2e <- mkPulseWire;
    PulseWire retired <- mkPulseWire;
    PulseWire finish_fence <- mkPulseWire;
    PulseWire finish_close <- mkPulseWire;
    RWire#(Tuple3#(key_t, HybridCounter, HybridCounter)) fence_event <- mkRWire;
    RWire#(Tuple3#(key_t, HybridCounter, HybridCounter)) close_event <- mkRWire;

    rule account (live || q > 0);
        // All destination state transitions share the accounting update. In
        // particular, a management write must not suppress a retirement pulse.
        let next_received = received + (arrived ? 1 : 0);
        Bool new_fence = False;
        Bool new_close = False;
        Bool next_fence_seen = fence_seen;
        if (fence_event.wget matches tagged Valid {.k, .e, .n}) begin
            if (live && !private_mode && !close_seen && k == active_key && e == mode_epoch) begin
                if (n < next_received || (fence_seen && n != fence_count)) begin
                    $display("FATAL inconsistent hybrid fence"); $finish(1);
                end else begin
                    new_fence = True;
                    next_fence_seen = True;
                    fence_count <= n;
                end
            end
        end
        if (close_event.wget matches tagged Valid {.k, .e, .n}) begin
            if (live && !fence_seen && k == active_key && e == mode_epoch) begin
                if (n < next_received || (close_seen && n != close_count)) begin
                    $display("FATAL inconsistent hybrid close"); $finish(1);
                end else begin
                    new_close = True;
                    close_seen <= True;
                    close_count <= n;
                end
            end
        end
        if (new_fence && new_close) begin
            $display("FATAL simultaneous hybrid fence and close"); $finish(1);
        end
        let next_q = q + (arrived ? 1 : 0) - (retired ? 1 : 0);
        let next_r = r - (arrived_e2e ? 1 : 0);
        if (finish_fence || finish_close) begin
            next_r = 0;
            if (finish_close) live <= False;
            else if (mode_epoch == maxBound) begin
                $display("FATAL hybrid destination mode epoch overflow"); $finish(1);
            end else begin
                private_mode <= True;
                mode_epoch <= mode_epoch + 1;
                next_fence_seen = False;
            end
        end
        else if (live && !private_mode && !fence_seen && !close_seen && !new_fence && !new_close) begin
            let used = next_q + next_r;
            let extra = window > used ? window - used : 0;
            HybridCounter increment = zeroExtend(extra);
            if (total_granted > maxBound - increment) begin
                $display("FATAL hybrid grant counter overflow"); $finish(1);
            end else total_granted <= total_granted + increment;
            next_r = next_r + extra;
        end
        q <= next_q;
        r <= next_r;
        received <= next_received;
        fence_seen <= next_fence_seen;
    endrule

    function Bool space(Bool p) = live && p == private_mode &&
        (p ? q + r < fromInteger(valueOf(capacity)) : r > 0);

    method Action open(key_t k, Bool p,
        UInt#(TLog#(TAdd#(capacity, 1))) w) if (!live && q == 0);
        // Full ownership identity is supplied by integration (source and
        // generation), because generations alone are only source scoped.
        if (w > fromInteger(valueOf(capacity))) begin
            $display("FATAL hybrid destination window exceeds capacity"); $finish(1);
        end else begin
            live <= True;
            active_key <= k;
            private_mode <= p;
            mode_epoch <= 0;
            received <= 0;
            total_granted <= 0;
            r <= 0;
            window <= w;
            fence_seen <= False;
            close_seen <= False;
        end
    endmethod
    method Bool can_arrive(Bool p) = space(p);
    // The external payload FIFO must use this same admission decision. Full
    // occupancy requires one retire cycle before arrival can restart; reading
    // the retire pulse here would make an atomic arrive+retire caller cyclic.
    method Action arrive(key_t k, HybridCounter e, HybridCounter sequence_number, Bool p)
        if (live && q < fromInteger(valueOf(capacity)));
        if (!space(p) || k != active_key || e != mode_epoch || sequence_number != received || received == maxBound ||
            (fence_seen && received >= fence_count) || (close_seen && received >= close_count)) begin
            $display("FATAL hybrid stale, reordered or unadmitted arrival"); $finish(1);
        end else begin
            arrived.send;
            if (!p) arrived_e2e.send;
        end
    endmethod
    method Action retire if (q > 0);
        retired.send;
    endmethod
    method Action fence(key_t k, HybridCounter e, HybridCounter n);
        fence_event.wset(tuple3(k, e, n));
    endmethod
    method Bool fence_ready = live && fence_seen && received == fence_count;
    method Action ack_fence if (live && fence_seen && received == fence_count);
        finish_fence.send;
    endmethod
    method Action close(key_t k, HybridCounter e, HybridCounter n);
        close_event.wset(tuple3(k, e, n));
    endmethod
    method Bool close_ready = live && close_seen && received == close_count;
    method Action ack_close if (live && close_seen && received == close_count);
        finish_close.send;
    endmethod
    method Bool reusable = !live && q == 0;
    method UInt#(TLog#(TAdd#(capacity, 1))) occupied = q;
    method UInt#(TLog#(TAdd#(capacity, 1))) reserved = r;
    method HybridCounter granted = total_granted;
endmodule
endpackage
