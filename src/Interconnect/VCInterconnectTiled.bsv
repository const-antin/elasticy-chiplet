// Tiled VC interconnect: 2x2 tiles assembled into larger grids.
// This file is separate so plain builds don't pull in tile code.

import FIFOF::*;
import Vector::*;
import List::*;
import Connectable::*;
import GetPut::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import VCInterconnect::*;
import Parameters::*;

// ============================================================================
// VCTile2x2: 2x2 interconnect with coordinate offsets and exposed edge links.
// Edge links: 2 per direction (2 up, 2 down, 2 left, 2 right).
// ============================================================================

interface VCTile2x2Ifc#(numeric type num_ports);
    interface Vector#(2, Vector#(2, Vector#(num_ports, RecvCommit#(DataWithTarget)))) recv;
    interface Vector#(2, Vector#(2, Vector#(num_ports, SendCommit#(ChannelMessageBits)))) get;
    interface Vector#(2, Vector#(2, Vector#(num_ports, SendCommit#(Maybe#(ChannelMessageBits))))) get_maybe;

    interface Vector#(2, Get#(VCDataFlit)) data_right_out;
    interface Vector#(2, Put#(VCDataFlit)) data_right_in;
    interface Vector#(2, Get#(VCDataFlit)) data_left_out;
    interface Vector#(2, Put#(VCDataFlit)) data_left_in;
    interface Vector#(2, Get#(VCDataFlit)) data_top_out;
    interface Vector#(2, Put#(VCDataFlit)) data_top_in;
    interface Vector#(2, Get#(VCDataFlit)) data_bottom_out;
    interface Vector#(2, Put#(VCDataFlit)) data_bottom_in;

    interface Vector#(2, Get#(VCCreditFlit)) credit_right_out;
    interface Vector#(2, Put#(VCCreditFlit)) credit_right_in;
    interface Vector#(2, Get#(VCCreditFlit)) credit_left_out;
    interface Vector#(2, Put#(VCCreditFlit)) credit_left_in;
    interface Vector#(2, Get#(VCCreditFlit)) credit_top_out;
    interface Vector#(2, Put#(VCCreditFlit)) credit_top_in;
    interface Vector#(2, Get#(VCCreditFlit)) credit_bottom_out;
    interface Vector#(2, Put#(VCCreditFlit)) credit_bottom_in;
endinterface

(* synthesize *)
module mkVCTile2x2#(Int#(32) x_offset, Int#(32) y_offset)
    (VCTile2x2Ifc#(4))
    provisos (Add#(1, _a, 4), Add#(4, 0, 4));

    Vector#(2, Vector#(2, Vector#(4, VCInputUnitIfc))) input_units = newVector;
    Vector#(2, Vector#(2, Vector#(4, VCOutputUnitIfc))) output_units = newVector;
    Vector#(2, Vector#(2, VCRouterIfc#(ChannelMessageBits, 4))) data_routers = newVector;
    Vector#(2, Vector#(2, VCRouterIfc#(Credit, 4))) credit_routers = newVector;

    for (Int#(32) y = 0; y < 2; y = y + 1) begin
        for (Int#(32) x = 0; x < 2; x = x + 1) begin
            Int#(32) gx = x_offset + x;
            Int#(32) gy = y_offset + y;
            data_routers[y][x] <- mkVCChannelMessageRouter(unpack(pack(gx)), unpack(pack(gy)));
            credit_routers[y][x] <- mkVCCreditRouter(unpack(pack(gx)), unpack(pack(gy)));

            for (Int#(32) p = 0; p < 4; p = p + 1) begin
                VCID vc = truncate(pack(p));
                Bit#(4) pid = truncate(pack(p));
                input_units[y][x][p] <- mkVCInputUnit_Synth(gx, gy, vc, pid);
                output_units[y][x][p] <- mkVCOutputUnit_Synth(gx, gy, vc, pid);

                rule connect_iu_to_dr;
                    let flit <- input_units[y][x][p].get_next();
                    data_routers[y][x].ext_in[p].enq(flit);
                endrule

                rule connect_credit_out;
                    let cr <- output_units[y][x][p].get_credit();
                    credit_routers[y][x].ext_in[p].enq(cr);
                endrule
            end

            rule dr_to_ou_0; let f <- data_routers[y][x].into_ext_0(); output_units[y][x][0].put(f); endrule
            rule dr_to_ou_1; let f <- data_routers[y][x].into_ext_1(); output_units[y][x][1].put(f); endrule
            rule dr_to_ou_2; let f <- data_routers[y][x].into_ext_2(); output_units[y][x][2].put(f); endrule
            rule dr_to_ou_3; let f <- data_routers[y][x].into_ext_3(); output_units[y][x][3].put(f); endrule

            rule cr_to_iu_0; let f <- credit_routers[y][x].into_ext_0(); input_units[y][x][0].put_credit(f); endrule
            rule cr_to_iu_1; let f <- credit_routers[y][x].into_ext_1(); input_units[y][x][1].put_credit(f); endrule
            rule cr_to_iu_2; let f <- credit_routers[y][x].into_ext_2(); input_units[y][x][2].put_credit(f); endrule
            rule cr_to_iu_3; let f <- credit_routers[y][x].into_ext_3(); input_units[y][x][3].put_credit(f); endrule
        end
    end

    for (Int#(32) y = 0; y < 2; y = y + 1) begin
        rule connect_data_right;
            let f <- data_routers[y][0].into_right();
            data_routers[y][1].put_left(f);
        endrule
        rule connect_data_left;
            let f <- data_routers[y][1].into_left();
            data_routers[y][0].put_right(f);
        endrule
        rule connect_credit_right;
            let f <- credit_routers[y][0].into_right();
            credit_routers[y][1].put_left(f);
        endrule
        rule connect_credit_left;
            let f <- credit_routers[y][1].into_left();
            credit_routers[y][0].put_right(f);
        endrule
    end

    for (Int#(32) x = 0; x < 2; x = x + 1) begin
        rule connect_data_down;
            let f <- data_routers[0][x].into_bottom();
            data_routers[1][x].put_top(f);
        endrule
        rule connect_data_up;
            let f <- data_routers[1][x].into_top();
            data_routers[0][x].put_bottom(f);
        endrule
        rule connect_credit_down;
            let f <- credit_routers[0][x].into_bottom();
            credit_routers[1][x].put_top(f);
        endrule
        rule connect_credit_up;
            let f <- credit_routers[1][x].into_top();
            credit_routers[0][x].put_bottom(f);
        endrule
    end

    function RecvCommit#(DataWithTarget) do_recv(VCInputUnitIfc u) = u.recv;
    function SendCommit#(ChannelMessageBits) do_send(VCOutputUnitIfc u) = u.send;
    function SendCommit#(Maybe#(ChannelMessageBits)) do_send_maybe(VCOutputUnitIfc u) = u.send_maybe;

    interface recv = map(map(map(do_recv)), input_units);
    interface get = map(map(map(do_send)), output_units);
    interface get_maybe = map(map(map(do_send_maybe)), output_units);

    interface data_right_out = cons(
        (interface Get; method ActionValue#(VCDataFlit) get() = data_routers[0][1].into_right; endinterface),
        cons((interface Get; method ActionValue#(VCDataFlit) get() = data_routers[1][1].into_right; endinterface), nil));
    interface data_right_in = cons(
        (interface Put; method Action put(VCDataFlit x) = data_routers[0][1].put_right(x); endinterface),
        cons((interface Put; method Action put(VCDataFlit x) = data_routers[1][1].put_right(x); endinterface), nil));
    interface data_left_out = cons(
        (interface Get; method ActionValue#(VCDataFlit) get() = data_routers[0][0].into_left; endinterface),
        cons((interface Get; method ActionValue#(VCDataFlit) get() = data_routers[1][0].into_left; endinterface), nil));
    interface data_left_in = cons(
        (interface Put; method Action put(VCDataFlit x) = data_routers[0][0].put_left(x); endinterface),
        cons((interface Put; method Action put(VCDataFlit x) = data_routers[1][0].put_left(x); endinterface), nil));
    interface data_top_out = cons(
        (interface Get; method ActionValue#(VCDataFlit) get() = data_routers[0][0].into_top; endinterface),
        cons((interface Get; method ActionValue#(VCDataFlit) get() = data_routers[0][1].into_top; endinterface), nil));
    interface data_top_in = cons(
        (interface Put; method Action put(VCDataFlit x) = data_routers[0][0].put_top(x); endinterface),
        cons((interface Put; method Action put(VCDataFlit x) = data_routers[0][1].put_top(x); endinterface), nil));
    interface data_bottom_out = cons(
        (interface Get; method ActionValue#(VCDataFlit) get() = data_routers[1][0].into_bottom; endinterface),
        cons((interface Get; method ActionValue#(VCDataFlit) get() = data_routers[1][1].into_bottom; endinterface), nil));
    interface data_bottom_in = cons(
        (interface Put; method Action put(VCDataFlit x) = data_routers[1][0].put_bottom(x); endinterface),
        cons((interface Put; method Action put(VCDataFlit x) = data_routers[1][1].put_bottom(x); endinterface), nil));

    interface credit_right_out = cons(
        (interface Get; method ActionValue#(VCCreditFlit) get() = credit_routers[0][1].into_right; endinterface),
        cons((interface Get; method ActionValue#(VCCreditFlit) get() = credit_routers[1][1].into_right; endinterface), nil));
    interface credit_right_in = cons(
        (interface Put; method Action put(VCCreditFlit x) = credit_routers[0][1].put_right(x); endinterface),
        cons((interface Put; method Action put(VCCreditFlit x) = credit_routers[1][1].put_right(x); endinterface), nil));
    interface credit_left_out = cons(
        (interface Get; method ActionValue#(VCCreditFlit) get() = credit_routers[0][0].into_left; endinterface),
        cons((interface Get; method ActionValue#(VCCreditFlit) get() = credit_routers[1][0].into_left; endinterface), nil));
    interface credit_left_in = cons(
        (interface Put; method Action put(VCCreditFlit x) = credit_routers[0][0].put_left(x); endinterface),
        cons((interface Put; method Action put(VCCreditFlit x) = credit_routers[1][0].put_left(x); endinterface), nil));
    interface credit_top_out = cons(
        (interface Get; method ActionValue#(VCCreditFlit) get() = credit_routers[0][0].into_top; endinterface),
        cons((interface Get; method ActionValue#(VCCreditFlit) get() = credit_routers[0][1].into_top; endinterface), nil));
    interface credit_top_in = cons(
        (interface Put; method Action put(VCCreditFlit x) = credit_routers[0][0].put_top(x); endinterface),
        cons((interface Put; method Action put(VCCreditFlit x) = credit_routers[0][1].put_top(x); endinterface), nil));
    interface credit_bottom_out = cons(
        (interface Get; method ActionValue#(VCCreditFlit) get() = credit_routers[1][0].into_bottom; endinterface),
        cons((interface Get; method ActionValue#(VCCreditFlit) get() = credit_routers[1][1].into_bottom; endinterface), nil));
    interface credit_bottom_in = cons(
        (interface Put; method Action put(VCCreditFlit x) = credit_routers[1][0].put_bottom(x); endinterface),
        cons((interface Put; method Action put(VCCreditFlit x) = credit_routers[1][1].put_bottom(x); endinterface), nil));
endmodule

// ============================================================================
// mkTiledVCInterconnect2x2: Assemble 2x2 tiles into a 4x4 grid.
// ============================================================================

module mkTiledVCInterconnect2x2 (VCInterconnectIfc#(4, 4, 4))
    provisos (Add#(1, _a, 4), Add#(4, 0, 4));

    Vector#(2, Vector#(2, VCTile2x2Ifc#(4))) tiles = newVector;

    tiles[0][0] <- mkVCTile2x2(0, 0);
    tiles[0][1] <- mkVCTile2x2(2, 0);
    tiles[1][0] <- mkVCTile2x2(0, 2);
    tiles[1][1] <- mkVCTile2x2(2, 2);

    for (Int#(32) ty = 0; ty < 2; ty = ty + 1) begin
        for (Int#(32) k = 0; k < 2; k = k + 1) begin
            mkConnection(tiles[ty][0].data_right_out[k], tiles[ty][1].data_left_in[k]);
            mkConnection(tiles[ty][1].data_left_out[k], tiles[ty][0].data_right_in[k]);
            mkConnection(tiles[ty][0].credit_right_out[k], tiles[ty][1].credit_left_in[k]);
            mkConnection(tiles[ty][1].credit_left_out[k], tiles[ty][0].credit_right_in[k]);
        end
    end

    for (Int#(32) tx = 0; tx < 2; tx = tx + 1) begin
        for (Int#(32) k = 0; k < 2; k = k + 1) begin
            mkConnection(tiles[0][tx].data_bottom_out[k], tiles[1][tx].data_top_in[k]);
            mkConnection(tiles[1][tx].data_top_out[k], tiles[0][tx].data_bottom_in[k]);
            mkConnection(tiles[0][tx].credit_bottom_out[k], tiles[1][tx].credit_top_in[k]);
            mkConnection(tiles[1][tx].credit_top_out[k], tiles[0][tx].credit_bottom_in[k]);
        end
    end

    function Vector#(4, RecvCommit#(DataWithTarget)) get_recv_row(Integer gy, Integer gx);
        function RecvCommit#(DataWithTarget) fn(Integer p);
            return tiles[gy/2][gx/2].recv[gy%2][gx%2][p];
        endfunction
        return genWith(fn);
    endfunction
    function Vector#(4, Vector#(4, RecvCommit#(DataWithTarget))) get_recv_mat(Integer gy);
        function Vector#(4, RecvCommit#(DataWithTarget)) fn(Integer gx);
            return get_recv_row(gy, gx);
        endfunction
        return genWith(fn);
    endfunction

    function Vector#(4, SendCommit#(ChannelMessageBits)) get_send_row(Integer gy, Integer gx);
        function SendCommit#(ChannelMessageBits) fn(Integer p);
            return tiles[gy/2][gx/2].get[gy%2][gx%2][p];
        endfunction
        return genWith(fn);
    endfunction
    function Vector#(4, Vector#(4, SendCommit#(ChannelMessageBits))) get_send_mat(Integer gy);
        function Vector#(4, SendCommit#(ChannelMessageBits)) fn(Integer gx);
            return get_send_row(gy, gx);
        endfunction
        return genWith(fn);
    endfunction

    function Vector#(4, SendCommit#(Maybe#(ChannelMessageBits))) get_send_maybe_row(Integer gy, Integer gx);
        function SendCommit#(Maybe#(ChannelMessageBits)) fn(Integer p);
            return tiles[gy/2][gx/2].get_maybe[gy%2][gx%2][p];
        endfunction
        return genWith(fn);
    endfunction
    function Vector#(4, Vector#(4, SendCommit#(Maybe#(ChannelMessageBits)))) get_send_maybe_mat(Integer gy);
        function Vector#(4, SendCommit#(Maybe#(ChannelMessageBits))) fn(Integer gx);
            return get_send_maybe_row(gy, gx);
        endfunction
        return genWith(fn);
    endfunction

    interface recv = genWith(get_recv_mat);
    interface get = genWith(get_send_mat);
    interface get_maybe = genWith(get_send_maybe_mat);
endmodule

// ============================================================================
// mkTiledVCInterconnect5x4: 2x2 tiles for cols 0-3 + plain column for col 4.
// Produces VCInterconnectIfc#(5, 4, 4) for use in ModernHeteroSystem.
// ============================================================================

module mkTiledVCInterconnect5x4 (VCInterconnectIfc#(5, 4, 4))
    provisos (Add#(1, _a, 4), Add#(4, 0, 4));

    // 2x2 grid of tiles covering columns 0-3, rows 0-3
    Vector#(2, Vector#(2, VCTile2x2Ifc#(4))) tiles = newVector;
    tiles[0][0] <- mkVCTile2x2(0, 0);
    tiles[0][1] <- mkVCTile2x2(2, 0);
    tiles[1][0] <- mkVCTile2x2(0, 2);
    tiles[1][1] <- mkVCTile2x2(2, 2);

    // Inter-tile horizontal connections
    for (Int#(32) ty = 0; ty < 2; ty = ty + 1) begin
        for (Int#(32) k = 0; k < 2; k = k + 1) begin
            mkConnection(tiles[ty][0].data_right_out[k], tiles[ty][1].data_left_in[k]);
            mkConnection(tiles[ty][1].data_left_out[k], tiles[ty][0].data_right_in[k]);
            mkConnection(tiles[ty][0].credit_right_out[k], tiles[ty][1].credit_left_in[k]);
            mkConnection(tiles[ty][1].credit_left_out[k], tiles[ty][0].credit_right_in[k]);
        end
    end

    // Inter-tile vertical connections
    for (Int#(32) tx = 0; tx < 2; tx = tx + 1) begin
        for (Int#(32) k = 0; k < 2; k = k + 1) begin
            mkConnection(tiles[0][tx].data_bottom_out[k], tiles[1][tx].data_top_in[k]);
            mkConnection(tiles[1][tx].data_top_out[k], tiles[0][tx].data_bottom_in[k]);
            mkConnection(tiles[0][tx].credit_bottom_out[k], tiles[1][tx].credit_top_in[k]);
            mkConnection(tiles[1][tx].credit_top_out[k], tiles[0][tx].credit_bottom_in[k]);
        end
    end

    // Column 4: individual routers + input/output units
    Vector#(4, VCRouterIfc#(ChannelMessageBits, 4)) col4_dr = newVector;
    Vector#(4, VCRouterIfc#(Credit, 4)) col4_cr = newVector;
    Vector#(4, Vector#(4, VCInputUnitIfc)) col4_iu = newVector;
    Vector#(4, Vector#(4, VCOutputUnitIfc)) col4_ou = newVector;

    for (Int#(32) y = 0; y < 4; y = y + 1) begin
        col4_dr[y] <- mkVCChannelMessageRouter(4, unpack(pack(y)));
        col4_cr[y] <- mkVCCreditRouter(4, unpack(pack(y)));

        for (Int#(32) p = 0; p < 4; p = p + 1) begin
            VCID vc = truncate(pack(p));
            Bit#(4) pid = truncate(pack(p));
            col4_iu[y][p] <- mkVCInputUnit_Synth(4, y, vc, pid);
            col4_ou[y][p] <- mkVCOutputUnit_Synth(4, y, vc, pid);

            rule connect_iu_to_dr;
                let flit <- col4_iu[y][p].get_next();
                col4_dr[y].ext_in[p].enq(flit);
            endrule

            rule connect_credit_out;
                let cr <- col4_ou[y][p].get_credit();
                col4_cr[y].ext_in[p].enq(cr);
            endrule
        end

        rule dr_to_ou_0; let f <- col4_dr[y].into_ext_0(); col4_ou[y][0].put(f); endrule
        rule dr_to_ou_1; let f <- col4_dr[y].into_ext_1(); col4_ou[y][1].put(f); endrule
        rule dr_to_ou_2; let f <- col4_dr[y].into_ext_2(); col4_ou[y][2].put(f); endrule
        rule dr_to_ou_3; let f <- col4_dr[y].into_ext_3(); col4_ou[y][3].put(f); endrule

        rule cr_to_iu_0; let f <- col4_cr[y].into_ext_0(); col4_iu[y][0].put_credit(f); endrule
        rule cr_to_iu_1; let f <- col4_cr[y].into_ext_1(); col4_iu[y][1].put_credit(f); endrule
        rule cr_to_iu_2; let f <- col4_cr[y].into_ext_2(); col4_iu[y][2].put_credit(f); endrule
        rule cr_to_iu_3; let f <- col4_cr[y].into_ext_3(); col4_iu[y][3].put_credit(f); endrule
    end

    // Horizontal connections: tile right edge <-> column 4
    for (Integer y = 0; y < 4; y = y + 1) begin
        Integer ty = y / 2;
        Integer k = y % 2;

        rule connect_tile_data_right_to_col4;
            let f <- tiles[ty][1].data_right_out[k].get();
            col4_dr[y].put_left(f);
        endrule
        rule connect_col4_data_left_to_tile;
            let f <- col4_dr[y].into_left();
            tiles[ty][1].data_right_in[k].put(f);
        endrule
        rule connect_tile_credit_right_to_col4;
            let f <- tiles[ty][1].credit_right_out[k].get();
            col4_cr[y].put_left(f);
        endrule
        rule connect_col4_credit_left_to_tile;
            let f <- col4_cr[y].into_left();
            tiles[ty][1].credit_right_in[k].put(f);
        endrule
    end

    // Vertical connections within column 4
    for (Integer y = 0; y < 3; y = y + 1) begin
        rule connect_col4_data_down;
            let f <- col4_dr[y].into_bottom();
            col4_dr[y+1].put_top(f);
        endrule
        rule connect_col4_data_up;
            let f <- col4_dr[y+1].into_top();
            col4_dr[y].put_bottom(f);
        endrule
        rule connect_col4_credit_down;
            let f <- col4_cr[y].into_bottom();
            col4_cr[y+1].put_top(f);
        endrule
        rule connect_col4_credit_up;
            let f <- col4_cr[y+1].into_top();
            col4_cr[y].put_bottom(f);
        endrule
    end

    // Interface mapping
    function Vector#(4, RecvCommit#(DataWithTarget)) get_recv_row(Integer gy, Integer gx);
        function RecvCommit#(DataWithTarget) fn(Integer p);
            if (gx < 4)
                return tiles[gy/2][gx/2].recv[gy%2][gx%2][p];
            else
                return col4_iu[gy][p].recv;
        endfunction
        return genWith(fn);
    endfunction
    function Vector#(5, Vector#(4, RecvCommit#(DataWithTarget))) get_recv_mat(Integer gy);
        function Vector#(4, RecvCommit#(DataWithTarget)) fn(Integer gx);
            return get_recv_row(gy, gx);
        endfunction
        return genWith(fn);
    endfunction

    function Vector#(4, SendCommit#(ChannelMessageBits)) get_send_row(Integer gy, Integer gx);
        function SendCommit#(ChannelMessageBits) fn(Integer p);
            if (gx < 4)
                return tiles[gy/2][gx/2].get[gy%2][gx%2][p];
            else
                return col4_ou[gy][p].send;
        endfunction
        return genWith(fn);
    endfunction
    function Vector#(5, Vector#(4, SendCommit#(ChannelMessageBits))) get_send_mat(Integer gy);
        function Vector#(4, SendCommit#(ChannelMessageBits)) fn(Integer gx);
            return get_send_row(gy, gx);
        endfunction
        return genWith(fn);
    endfunction

    function Vector#(4, SendCommit#(Maybe#(ChannelMessageBits))) get_send_maybe_row(Integer gy, Integer gx);
        function SendCommit#(Maybe#(ChannelMessageBits)) fn(Integer p);
            if (gx < 4)
                return tiles[gy/2][gx/2].get_maybe[gy%2][gx%2][p];
            else
                return col4_ou[gy][p].send_maybe;
        endfunction
        return genWith(fn);
    endfunction
    function Vector#(5, Vector#(4, SendCommit#(Maybe#(ChannelMessageBits)))) get_send_maybe_mat(Integer gy);
        function Vector#(4, SendCommit#(Maybe#(ChannelMessageBits))) fn(Integer gx);
            return get_send_maybe_row(gy, gx);
        endfunction
        return genWith(fn);
    endfunction

    interface recv = genWith(get_recv_mat);
    interface get = genWith(get_send_mat);
    interface get_maybe = genWith(get_send_maybe_mat);
endmodule

// ============================================================================
// mkTiledVCInterconnect_GridN: Parameterized tiled interconnect for GRID_N.
// Tiles a (2N+1) x (2N+2) grid using N x (N+1) tiles of 2x2, plus an extra
// column of individual routers at x = 2N.
// ============================================================================

module mkTiledVCInterconnect_GridN
    (VCInterconnectIfc#(TAdd#(TMul#(2, GRID_N), 1),
                        TAdd#(TMul#(2, GRID_N), 2), 4))
    provisos (Add#(1, _a, 4), Add#(4, 0, 4));

    Integer n = valueOf(GRID_N);
    Integer tiles_x = n;
    Integer tiles_y = n + 1;
    Integer extra_x = 2 * n;
    Integer grid_h = 2 * n + 2;

    // Tile grid: GRID_N columns x (GRID_N+1) rows of 2x2 tiles
    Vector#(TAdd#(GRID_N, 1), Vector#(GRID_N, VCTile2x2Ifc#(4))) tiles = newVector;
    for (Integer ty = 0; ty < tiles_y; ty = ty + 1)
        for (Integer tx = 0; tx < tiles_x; tx = tx + 1)
            tiles[ty][tx] <- mkVCTile2x2(fromInteger(2*tx), fromInteger(2*ty));

    // Inter-tile horizontal connections
    for (Integer ty = 0; ty < tiles_y; ty = ty + 1)
        for (Integer tx = 0; tx < tiles_x - 1; tx = tx + 1)
            for (Integer k = 0; k < 2; k = k + 1) begin
                mkConnection(tiles[ty][tx].data_right_out[k], tiles[ty][tx+1].data_left_in[k]);
                mkConnection(tiles[ty][tx+1].data_left_out[k], tiles[ty][tx].data_right_in[k]);
                mkConnection(tiles[ty][tx].credit_right_out[k], tiles[ty][tx+1].credit_left_in[k]);
                mkConnection(tiles[ty][tx+1].credit_left_out[k], tiles[ty][tx].credit_right_in[k]);
            end

    // Inter-tile vertical connections
    for (Integer tx = 0; tx < tiles_x; tx = tx + 1)
        for (Integer ty = 0; ty < tiles_y - 1; ty = ty + 1)
            for (Integer k = 0; k < 2; k = k + 1) begin
                mkConnection(tiles[ty][tx].data_bottom_out[k], tiles[ty+1][tx].data_top_in[k]);
                mkConnection(tiles[ty+1][tx].data_top_out[k], tiles[ty][tx].data_bottom_in[k]);
                mkConnection(tiles[ty][tx].credit_bottom_out[k], tiles[ty+1][tx].credit_top_in[k]);
                mkConnection(tiles[ty+1][tx].credit_top_out[k], tiles[ty][tx].credit_bottom_in[k]);
            end

    // Extra column at x = 2*GRID_N: individual routers + I/O units
    Vector#(TAdd#(TMul#(2, GRID_N), 2), VCRouterIfc#(ChannelMessageBits, 4)) extra_dr = newVector;
    Vector#(TAdd#(TMul#(2, GRID_N), 2), VCRouterIfc#(Credit, 4)) extra_cr = newVector;
    Vector#(TAdd#(TMul#(2, GRID_N), 2), Vector#(4, VCInputUnitIfc)) extra_iu = newVector;
    Vector#(TAdd#(TMul#(2, GRID_N), 2), Vector#(4, VCOutputUnitIfc)) extra_ou = newVector;

    for (Integer y = 0; y < grid_h; y = y + 1) begin
        extra_dr[y] <- mkVCChannelMessageRouter(fromInteger(extra_x), fromInteger(y));
        extra_cr[y] <- mkVCCreditRouter(fromInteger(extra_x), fromInteger(y));

        for (Integer p = 0; p < 4; p = p + 1) begin
            VCID vc = fromInteger(p);
            Bit#(4) pid = fromInteger(p);
            extra_iu[y][p] <- mkVCInputUnit_Synth(fromInteger(extra_x), fromInteger(y), vc, pid);
            extra_ou[y][p] <- mkVCOutputUnit_Synth(fromInteger(extra_x), fromInteger(y), vc, pid);

            rule connect_iu_to_dr;
                let flit <- extra_iu[y][p].get_next();
                extra_dr[y].ext_in[p].enq(flit);
            endrule

            rule connect_credit_out;
                let cr <- extra_ou[y][p].get_credit();
                extra_cr[y].ext_in[p].enq(cr);
            endrule
        end

        rule dr_to_ou_0; let f <- extra_dr[y].into_ext_0(); extra_ou[y][0].put(f); endrule
        rule dr_to_ou_1; let f <- extra_dr[y].into_ext_1(); extra_ou[y][1].put(f); endrule
        rule dr_to_ou_2; let f <- extra_dr[y].into_ext_2(); extra_ou[y][2].put(f); endrule
        rule dr_to_ou_3; let f <- extra_dr[y].into_ext_3(); extra_ou[y][3].put(f); endrule

        rule cr_to_iu_0; let f <- extra_cr[y].into_ext_0(); extra_iu[y][0].put_credit(f); endrule
        rule cr_to_iu_1; let f <- extra_cr[y].into_ext_1(); extra_iu[y][1].put_credit(f); endrule
        rule cr_to_iu_2; let f <- extra_cr[y].into_ext_2(); extra_iu[y][2].put_credit(f); endrule
        rule cr_to_iu_3; let f <- extra_cr[y].into_ext_3(); extra_iu[y][3].put_credit(f); endrule
    end

    // Tile-to-extra-column horizontal connections
    for (Integer y = 0; y < grid_h; y = y + 1) begin
        Integer ty = y / 2;
        Integer k = y % 2;

        rule connect_tile_data_right_to_extra;
            let f <- tiles[ty][tiles_x-1].data_right_out[k].get();
            extra_dr[y].put_left(f);
        endrule
        rule connect_extra_data_left_to_tile;
            let f <- extra_dr[y].into_left();
            tiles[ty][tiles_x-1].data_right_in[k].put(f);
        endrule
        rule connect_tile_credit_right_to_extra;
            let f <- tiles[ty][tiles_x-1].credit_right_out[k].get();
            extra_cr[y].put_left(f);
        endrule
        rule connect_extra_credit_left_to_tile;
            let f <- extra_cr[y].into_left();
            tiles[ty][tiles_x-1].credit_right_in[k].put(f);
        endrule
    end

    // Extra column vertical connections
    for (Integer y = 0; y < grid_h - 1; y = y + 1) begin
        rule connect_extra_data_down;
            let f <- extra_dr[y].into_bottom();
            extra_dr[y+1].put_top(f);
        endrule
        rule connect_extra_data_up;
            let f <- extra_dr[y+1].into_top();
            extra_dr[y].put_bottom(f);
        endrule
        rule connect_extra_credit_down;
            let f <- extra_cr[y].into_bottom();
            extra_cr[y+1].put_top(f);
        endrule
        rule connect_extra_credit_up;
            let f <- extra_cr[y+1].into_top();
            extra_cr[y].put_bottom(f);
        endrule
    end

    // Interface mapping: route (gy, gx, p) to tile or extra column
    function Vector#(4, RecvCommit#(DataWithTarget)) get_recv_row(Integer gy, Integer gx);
        function RecvCommit#(DataWithTarget) fn(Integer p);
            if (gx < extra_x)
                return tiles[gy/2][gx/2].recv[gy%2][gx%2][p];
            else
                return extra_iu[gy][p].recv;
        endfunction
        return genWith(fn);
    endfunction
    function Vector#(TAdd#(TMul#(2, GRID_N), 1), Vector#(4, RecvCommit#(DataWithTarget))) get_recv_mat(Integer gy);
        function Vector#(4, RecvCommit#(DataWithTarget)) fn(Integer gx);
            return get_recv_row(gy, gx);
        endfunction
        return genWith(fn);
    endfunction

    function Vector#(4, SendCommit#(ChannelMessageBits)) get_send_row(Integer gy, Integer gx);
        function SendCommit#(ChannelMessageBits) fn(Integer p);
            if (gx < extra_x)
                return tiles[gy/2][gx/2].get[gy%2][gx%2][p];
            else
                return extra_ou[gy][p].send;
        endfunction
        return genWith(fn);
    endfunction
    function Vector#(TAdd#(TMul#(2, GRID_N), 1), Vector#(4, SendCommit#(ChannelMessageBits))) get_send_mat(Integer gy);
        function Vector#(4, SendCommit#(ChannelMessageBits)) fn(Integer gx);
            return get_send_row(gy, gx);
        endfunction
        return genWith(fn);
    endfunction

    function Vector#(4, SendCommit#(Maybe#(ChannelMessageBits))) get_send_maybe_row(Integer gy, Integer gx);
        function SendCommit#(Maybe#(ChannelMessageBits)) fn(Integer p);
            if (gx < extra_x)
                return tiles[gy/2][gx/2].get_maybe[gy%2][gx%2][p];
            else
                return extra_ou[gy][p].send_maybe;
        endfunction
        return genWith(fn);
    endfunction
    function Vector#(TAdd#(TMul#(2, GRID_N), 1), Vector#(4, SendCommit#(Maybe#(ChannelMessageBits)))) get_send_maybe_mat(Integer gy);
        function Vector#(4, SendCommit#(Maybe#(ChannelMessageBits))) fn(Integer gx);
            return get_send_maybe_row(gy, gx);
        endfunction
        return genWith(fn);
    endfunction

    interface recv = genWith(get_recv_mat);
    interface get = genWith(get_send_mat);
    interface get_maybe = genWith(get_send_maybe_mat);
endmodule
