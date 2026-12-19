package OffChipCredit;

import Vector::*;
import ConfigReg::*;
import Assert::*;

// Global off-chip bandwidth shaper: shared read/write token buckets.
//
// Preferred: OffChipCreditHubIfc — one rule debits each pool once per cycle and can
// grant many clients (round-robin scan, one pass) while credits last. PMUs call
// read_granted(client_id) / write_granted(client_id) (per-slot Reg snapshot, muxed by id).
//
// Legacy: OffChipCreditTryIfc — at most one successful debit per pool per cycle among
// all try_consume_* callers.

// Per-client view: PMUs read these instead of calling try_consume_*.
interface OffChipCreditClientIfc;
    method Bool read_granted();
    method Bool write_granted();
endinterface

// Cover the UInt#(8) client-ID space, including GRID_N5 IO/PMU/MMU endpoints.
// These are want/grant bookkeeping bits, not payload buffers or extra credits.
// Only indices < n_active participate in arbitration.
typedef 256 OFFCHIP_HUB_MAX_CLIENTS;

interface OffChipCreditHubIfc;
    method Bool read_granted(UInt#(8) client_id);
    method Bool write_granted(UInt#(8) client_id);
endinterface

interface OffChipCreditTryIfc;
    method ActionValue#(Bool) try_consume_read(UInt#(8) client_id);
    method ActionValue#(Bool) try_consume_write(UInt#(8) client_id);
endinterface

(* synthesize *)
module mkOffChipCreditClientBypass(OffChipCreditClientIfc);
    method Bool read_granted();
        return True;
    endmethod
    method Bool write_granted();
        return True;
    endmethod
endmodule

module mkOffChipCreditMultiBypass(OffChipCreditHubIfc);
    method Bool read_granted(UInt#(8) client_id);
        return True;
    endmethod
    method Bool write_granted(UInt#(8) client_id);
        return True;
    endmethod
endmodule

// n_active: number of logical clients (IO+PMU); must be <= OFFCHIP_HUB_MAX_CLIENTS.
module mkOffChipCreditTieredMultiArbiter#(
        Integer n_active,
        UInt#(32) read_refill_per_cycle,
        UInt#(32) write_refill_per_cycle,
        UInt#(32) read_bucket_max,
        UInt#(32) write_bucket_max,
        function Bool fnReadWant(UInt#(8) j),
        function UInt#(32) fnReadCost(UInt#(8) j),
        function Bit#(2) fnReadTier(UInt#(8) j),
        function Bool fnWriteWant(UInt#(8) j),
        function UInt#(32) fnWriteCost(UInt#(8) j)
    ) (OffChipCreditHubIfc);

    staticAssert(n_active > 0 && n_active <= valueOf(OFFCHIP_HUB_MAX_CLIENTS),
        "Off-chip credit hub needs 1..256 clients (8-bit client IDs)");

    Reg#(UInt#(32)) read_pool_c[2] <- mkCReg(2, read_bucket_max);
    Reg#(UInt#(32)) write_pool_c[2] <- mkCReg(2, write_bucket_max);
    Reg#(UInt#(8)) rr_read <- mkReg(0);
    Reg#(UInt#(8)) rr_write <- mkReg(0);
    Reg#(Bit#(OFFCHIP_HUB_MAX_CLIENTS)) rd_grant <- mkConfigReg(0);
    Reg#(Bit#(OFFCHIP_HUB_MAX_CLIENTS)) wr_grant <- mkConfigReg(0);

    function UInt#(32) umin(UInt#(32) a, UInt#(32) b);
        return (a < b) ? a : b;
    endfunction

    (* descending_urgency = "offchip_credit_refill, offchip_credit_arb" *)
    rule offchip_credit_refill(True);
        read_pool_c[0] <= umin(read_bucket_max, read_pool_c[0] + read_refill_per_cycle);
        write_pool_c[0] <= umin(write_bucket_max, write_pool_c[0] + write_refill_per_cycle);
    endrule

    rule offchip_credit_arb(True);
        // Compact static-indexed 2-tier priority (tier 0: demand occ<64 + PMU/MMU;
        // tier 1: speculative prefetch occ>=64) with packed Bit#(256) grant mask.
        Bit#(OFFCHIP_HUB_MAX_CLIENTS) rg = 0;
        UInt#(32) rem_r = read_pool_c[1];
        UInt#(8) rr_r = rr_read;
        UInt#(8) new_rr_r = rr_r;
        for (Integer i = 0; i < n_active; i = i + 1) begin
            UInt#(8) ui = fromInteger(i);
            Bool w = fnReadWant(ui);
            Bool u = (fnReadTier(ui) == 0);
            UInt#(32) need_r = fnReadCost(ui);
            if (w && u && ui >= rr_r && rem_r >= need_r) begin
                rem_r = rem_r - need_r;
                new_rr_r = fromInteger((i + 1 == n_active) ? 0 : (i + 1));
                rg[i] = 1'b1;
            end
        end
        for (Integer i = 0; i < n_active; i = i + 1) begin
            UInt#(8) ui = fromInteger(i);
            Bool w = fnReadWant(ui);
            Bool u = (fnReadTier(ui) == 0);
            UInt#(32) need_r = fnReadCost(ui);
            if (w && u && ui < rr_r && rem_r >= need_r) begin
                rem_r = rem_r - need_r;
                new_rr_r = fromInteger((i + 1 == n_active) ? 0 : (i + 1));
                rg[i] = 1'b1;
            end
        end
        for (Integer i = 0; i < n_active; i = i + 1) begin
            UInt#(8) ui = fromInteger(i);
            Bool w = fnReadWant(ui);
            Bool u = (fnReadTier(ui) == 0);
            UInt#(32) need_r = fnReadCost(ui);
            if (w && !u && ui >= rr_r && rem_r >= need_r) begin
                rem_r = rem_r - need_r;
                new_rr_r = fromInteger((i + 1 == n_active) ? 0 : (i + 1));
                rg[i] = 1'b1;
            end
        end
        for (Integer i = 0; i < n_active; i = i + 1) begin
            UInt#(8) ui = fromInteger(i);
            Bool w = fnReadWant(ui);
            Bool u = (fnReadTier(ui) == 0);
            UInt#(32) need_r = fnReadCost(ui);
            if (w && !u && ui < rr_r && rem_r >= need_r) begin
                rem_r = rem_r - need_r;
                new_rr_r = fromInteger((i + 1 == n_active) ? 0 : (i + 1));
                rg[i] = 1'b1;
            end
        end
        read_pool_c[1] <= rem_r;
        rr_read <= new_rr_r;
        rd_grant <= rg;

        Bit#(OFFCHIP_HUB_MAX_CLIENTS) wg = 0;
        UInt#(32) rem_w = write_pool_c[1];
        UInt#(8) rr_w = rr_write;
        UInt#(8) new_rr_w = rr_w;
        for (Integer i = 0; i < n_active; i = i + 1) begin
            UInt#(8) ui = fromInteger(i);
            UInt#(32) need_w = fnWriteCost(ui);
            if (fnWriteWant(ui) && ui >= rr_w && rem_w >= need_w) begin
                rem_w = rem_w - need_w;
                new_rr_w = fromInteger((i + 1 == n_active) ? 0 : (i + 1));
                wg[i] = 1'b1;
            end
        end
        for (Integer i = 0; i < n_active; i = i + 1) begin
            UInt#(8) ui = fromInteger(i);
            UInt#(32) need_w = fnWriteCost(ui);
            if (fnWriteWant(ui) && ui < rr_w && rem_w >= need_w) begin
                rem_w = rem_w - need_w;
                new_rr_w = fromInteger((i + 1 == n_active) ? 0 : (i + 1));
                wg[i] = 1'b1;
            end
        end
        write_pool_c[1] <= rem_w;
        rr_write <= new_rr_w;
        wr_grant <= wg;
    endrule

    method Bool read_granted(UInt#(8) client_id) = unpack(rd_grant[client_id]);
    method Bool write_granted(UInt#(8) client_id) = unpack(wr_grant[client_id]);
endmodule

// n_active: number of logical clients (IO+PMU); must be <= OFFCHIP_HUB_MAX_CLIENTS.
module mkOffChipCreditMultiArbiter#(
        Integer n_active,
        UInt#(32) read_refill_per_cycle,
        UInt#(32) write_refill_per_cycle,
        UInt#(32) read_bucket_max,
        UInt#(32) write_bucket_max,
        function Bool fnReadWant(UInt#(8) j),
        function UInt#(32) fnReadCost(UInt#(8) j),
        function Bool fnWriteWant(UInt#(8) j),
        function UInt#(32) fnWriteCost(UInt#(8) j)
    ) (OffChipCreditHubIfc);

    staticAssert(n_active > 0 && n_active <= valueOf(OFFCHIP_HUB_MAX_CLIENTS),
        "Off-chip credit hub needs 1..256 clients (8-bit client IDs)");

    Reg#(UInt#(32)) read_pool_c[2] <- mkCReg(2, read_bucket_max);
    Reg#(UInt#(32)) write_pool_c[2] <- mkCReg(2, write_bucket_max);
    Reg#(UInt#(8)) rr_read <- mkReg(0);
    Reg#(UInt#(8)) rr_write <- mkReg(0);
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) rd_grant <- replicateM(mkConfigReg(False));
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) wr_grant <- replicateM(mkConfigReg(False));

    function UInt#(32) umin(UInt#(32) a, UInt#(32) b);
        return (a < b) ? a : b;
    endfunction

    (* descending_urgency = "offchip_credit_refill, offchip_credit_arb" *)
    // No fire_when_enabled: parent rules (e.g. oc_sample_*_offchip_want) write the same-cycle
    // want Regs this module reads via fnReadWant/fnWriteWant; fire_when_enabled on arb then fails G0005.
    rule offchip_credit_refill(True);
        read_pool_c[0] <= umin(read_bucket_max, read_pool_c[0] + read_refill_per_cycle);
        write_pool_c[0] <= umin(write_bucket_max, write_pool_c[0] + write_refill_per_cycle);
    endrule

    rule offchip_credit_arb(True);
        UInt#(32) nc = fromInteger(n_active);

        Vector#(OFFCHIP_HUB_MAX_CLIENTS, Bool) rg = replicate(False);
        UInt#(32) rem_r = read_pool_c[1];
        UInt#(8) rr_r = rr_read;
        UInt#(8) new_rr_r = rr_r;
        for (Integer k = 0; k < n_active; k = k + 1) begin
            UInt#(8) cid = truncate((extend(rr_r) + fromInteger(k)) % nc);
            UInt#(32) need_r = fnReadCost(cid);
            if (fnReadWant(cid) && rem_r >= need_r) begin
                rem_r = rem_r - need_r;
                new_rr_r = truncate((extend(cid) + 1) % nc);
                for (Integer ii = 0; ii < n_active; ii = ii + 1) begin
                    UInt#(8) uii = fromInteger(ii);
                    if (uii == cid)
                        rg[ii] = True;
                end
            end
        end
        read_pool_c[1] <= rem_r;
        rr_read <= new_rr_r;
        for (Integer gi = 0; gi < valueOf(OFFCHIP_HUB_MAX_CLIENTS); gi = gi + 1)
            rd_grant[gi] <= rg[gi];

        Vector#(OFFCHIP_HUB_MAX_CLIENTS, Bool) wg = replicate(False);
        UInt#(32) rem_w = write_pool_c[1];
        UInt#(8) rr_w = rr_write;
        UInt#(8) new_rr_w = rr_w;
        for (Integer k2 = 0; k2 < n_active; k2 = k2 + 1) begin
            UInt#(8) wid2 = truncate((extend(rr_w) + fromInteger(k2)) % nc);
            UInt#(32) need_w = fnWriteCost(wid2);
            if (fnWriteWant(wid2) && rem_w >= need_w) begin
                rem_w = rem_w - need_w;
                new_rr_w = truncate((extend(wid2) + 1) % nc);
                for (Integer jj = 0; jj < n_active; jj = jj + 1) begin
                    UInt#(8) ujj = fromInteger(jj);
                    if (ujj == wid2)
                        wg[jj] = True;
                end
            end
        end
        write_pool_c[1] <= rem_w;
        rr_write <= new_rr_w;
        for (Integer gj = 0; gj < valueOf(OFFCHIP_HUB_MAX_CLIENTS); gj = gj + 1)
            wr_grant[gj] <= wg[gj];
    endrule

    method Bool read_granted(UInt#(8) client_id);
        Bool b = False;
        for (Integer j = 0; j < valueOf(OFFCHIP_HUB_MAX_CLIENTS); j = j + 1)
            if (client_id == fromInteger(j))
                b = readReg(rd_grant[j]);
        return b;
    endmethod
    method Bool write_granted(UInt#(8) client_id);
        Bool wb = False;
        for (Integer j = 0; j < valueOf(OFFCHIP_HUB_MAX_CLIENTS); j = j + 1)
            if (client_id == fromInteger(j))
                wb = readReg(wr_grant[j]);
        return wb;
    endmethod
endmodule

(* synthesize *)
module mkOffChipCreditTryBypass(OffChipCreditTryIfc);
    method ActionValue#(Bool) try_consume_read(UInt#(8) client_id);
        actionvalue
            return True;
        endactionvalue
    endmethod
    method ActionValue#(Bool) try_consume_write(UInt#(8) client_id);
        actionvalue
            return True;
        endactionvalue
    endmethod
endmodule

module mkOffChipCreditArbiter#(
        Integer n_clients,
        UInt#(32) read_refill_per_cycle,
        UInt#(32) write_refill_per_cycle,
        UInt#(32) read_bucket_max,
        UInt#(32) write_bucket_max,
        function Bool fnReadWant(UInt#(8) j),
        function UInt#(32) fnReadCost(UInt#(8) j),
        function Bool fnWriteWant(UInt#(8) j),
        function UInt#(32) fnWriteCost(UInt#(8) j)
    ) (OffChipCreditTryIfc);

    Reg#(UInt#(32)) read_pool_c[2] <- mkCReg(2, read_bucket_max);
    Reg#(UInt#(32)) write_pool_c[2] <- mkCReg(2, write_bucket_max);
    Reg#(UInt#(8)) rr_read <- mkReg(0);
    Reg#(UInt#(8)) rr_write <- mkReg(0);

    function UInt#(32) umin(UInt#(32) a, UInt#(32) b);
        return (a < b) ? a : b;
    endfunction

    (* fire_when_enabled *)
    rule refill_pools(True);
        read_pool_c[0] <= umin(read_bucket_max, read_pool_c[0] + read_refill_per_cycle);
        write_pool_c[0] <= umin(write_bucket_max, write_pool_c[0] + write_refill_per_cycle);
    endrule

    function Maybe#(UInt#(8)) pick_read_winner();
        Maybe#(UInt#(8)) win = tagged Invalid;
        UInt#(32) nc = fromInteger(n_clients);
        for (Integer k = 0; k < n_clients; k = k + 1) begin
            UInt#(32) sum = extend(rr_read) + fromInteger(k);
            UInt#(8) cand = truncate(sum % nc);
            UInt#(32) need = fnReadCost(cand);
            if (!isValid(win) && fnReadWant(cand) && read_pool_c[1] >= need)
                win = tagged Valid cand;
        end
        return win;
    endfunction

    function Maybe#(UInt#(8)) pick_write_winner();
        Maybe#(UInt#(8)) win = tagged Invalid;
        UInt#(32) nc = fromInteger(n_clients);
        for (Integer k = 0; k < n_clients; k = k + 1) begin
            UInt#(32) sum = extend(rr_write) + fromInteger(k);
            UInt#(8) cand = truncate(sum % nc);
            UInt#(32) need = fnWriteCost(cand);
            if (!isValid(win) && fnWriteWant(cand) && write_pool_c[1] >= need)
                win = tagged Valid cand;
        end
        return win;
    endfunction

    method ActionValue#(Bool) try_consume_read(UInt#(8) client_id);
        actionvalue
            Bool ok = False;
            if (fnReadWant(client_id)) begin
                let win = pick_read_winner();
                if (win matches tagged Valid .w &&& w == client_id) begin
                    UInt#(32) cost = fnReadCost(client_id);
                    UInt#(32) nc = fromInteger(n_clients);
                    read_pool_c[1] <= read_pool_c[1] - cost;
                    rr_read <= truncate((extend(w) + 1) % nc);
                    ok = True;
                end
            end
            return ok;
        endactionvalue
    endmethod

    method ActionValue#(Bool) try_consume_write(UInt#(8) client_id);
        actionvalue
            Bool ok = False;
            if (fnWriteWant(client_id)) begin
                let win = pick_write_winner();
                if (win matches tagged Valid .w &&& w == client_id) begin
                    UInt#(32) cost = fnWriteCost(client_id);
                    UInt#(32) nc = fromInteger(n_clients);
                    write_pool_c[1] <= write_pool_c[1] - cost;
                    rr_write <= truncate((extend(w) + 1) % nc);
                    ok = True;
                end
            end
            return ok;
        endactionvalue
    endmethod
endmodule

endpackage
