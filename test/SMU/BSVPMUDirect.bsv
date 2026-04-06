import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import BSV_PMU::*;
import OffChipCredit::*;

(* synthesize *)
module mkBSVPMUDirect(Empty);
    Vector#(NUM_DIRS, Bool) no_nb = replicate(False);
    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiBypass;
    BSV_PMU_IFC pmu <- mkBSV_PMU(0, 0, no_nb, 0, 0, oc_hub);

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) tiles_received <- mkReg(0);
    Reg#(Bool) token_received <- mkReg(False);
    Reg#(Bool) token_fed_back <- mkReg(False);
    Reg#(ChannelMessageBits) saved_token <- mkRegU;

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    function ChannelMessage mkTileMsg(Tile t, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, 0, 0),
            id: gid, ctr: 0
        };
    endfunction

    // Present tile data to data_in
    Reg#(UInt#(8)) store_phase <- mkReg(0);

    rule count_cycles;
        cycle <= cycle + 1;
        if (cycle > 500) begin
            $display("TIMEOUT at cycle %0d", cycle);
            $finish(1);
        end
    endrule

    // Phase 0: Wait for allocation (rg_next_free becomes Valid)
    // Phase 1: Present tile 0 (st=0)
    // Phase 2: Present tile 1 (st=1, triggers token)
    // Phase 3: Wait for token
    // Phase 4: Feed token back
    // Phase 5: Wait for data out

    rule present_tile_0 (store_phase == 0);
        $display("[%0d] Presenting tile 0 (st=0)", cycle);
        pmu.data_in.datain(pack(mkTileMsg(0, 0)));
    endrule

    rule consume_tile_0 (store_phase == 0 &&& pmu.data_in.accept);
        $display("[%0d] Tile 0 ACCEPTED", cycle);
        store_phase <= 1;
    endrule

    rule present_tile_1 (store_phase == 1);
        $display("[%0d] Presenting tile 1 (st=1)", cycle);
        pmu.data_in.datain(pack(mkTileMsg(1, 1)));
    endrule

    rule consume_tile_1 (store_phase == 1 &&& pmu.data_in.accept);
        $display("[%0d] Tile 1 ACCEPTED", cycle);
        store_phase <= 2;
    endrule

    // Wait for token output
    rule check_token_out (store_phase == 2 &&& !token_received);
        if (pmu.token_out.dataout matches tagged Valid .bits) begin
            $display("[%0d] Got token output!", cycle);
            saved_token <= bits;
            pmu.token_out.ack;
            token_received <= True;
        end
    endrule

    // Feed token back as token_in
    rule feed_token_back (token_received &&& !token_fed_back);
        $display("[%0d] Feeding token back", cycle);
        pmu.token_in.datain(saved_token);
    endrule

    rule consume_token_back (token_received &&& !token_fed_back &&& pmu.token_in.accept);
        $display("[%0d] Token ACCEPTED by PMU", cycle);
        token_fed_back <= True;
    endrule

    // Receive loaded tiles via data_out
    rule receive_data (token_fed_back);
        if (pmu.data_out.dataout matches tagged Valid .bits) begin
            ChannelMessage cm = unpack(bits);
            $display("[%0d] Got data out %0d: ", cycle, tiles_received, fshow(cm.body));
            pmu.data_out.ack;
            tiles_received <= tiles_received + 1;
            if (tiles_received == 1) begin
                $display("TEST PASSED: All 2 tiles received");
                $finish(0);
            end
        end
    endrule

endmodule
