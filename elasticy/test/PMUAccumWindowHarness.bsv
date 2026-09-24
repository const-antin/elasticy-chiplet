package PMUAccumWindowHarness;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import Connectable::*;
import GetPut::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import ReconfigurableMemoryUnit::*;

// Reserve all issuer SRAM through the public lease interface, then accumulate
// four one-tile B2L heads on a real peer. Withhold each batch of four completions
// and return it in reverse order. This requires a full issuer window, exercises
// ring reuse on the next contribution, and checks publication after retirement.
module mkPMUAccumWindowHarness#(Bool reverse_completions)(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) pins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) pouts <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) ni <- mkFIFOF;
    FIFOF#(ChannelMessageBits) no <- mkFIFOF;
    FIFOF#(ChannelMessageBits) pni <- mkFIFOF;
    FIFOF#(ChannelMessageBits) pno <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 8, compute_type: ComputeType_PMU}, pid: 1};
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) pid <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(ins, outs, id, 0, 0, 0, ni, no, unpack(4'b1000));
    let peer <- mkMemoryUnit(pins, pouts, pid, 1, 0, 0, pni, pno, unpack(4'b0100));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) reserved <- mkReg(0);
    Reg#(Bool) lease_pending <- mkReg(False);
    Reg#(UInt#(32)) copies <- mkReg(3);
    Reg#(Bool) force_end <- mkReg(False);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) requests <- mkReg(0);
    Reg#(UInt#(32)) acknowledgements <- mkReg(0);
    Reg#(UInt#(32)) released <- mkReg(0);
    Reg#(UInt#(32)) update_start <- mkReg(0);
    Reg#(UInt#(32)) update_finish <- mkReg(0);
    Vector#(4, Reg#(PMUNocBits)) replies <- replicateM(mkRegU);
    Reg#(UInt#(3)) buffered <- mkReg(0);
    Reg#(Bool) returning <- mkReg(False);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) errors <- mkReg(0);
    Reg#(Bool) ended <- mkReg(False);
    function UInt#(32) expectedRequests() = 4 * (copies - 1) + (force_end ? 1 : 0);
    rule tick; cycle <= cycle + 1; endrule
    rule credits;
        rmu.offchip_read_credit_grant(True); rmu.offchip_write_credit_grant(True);
        peer.offchip_read_credit_grant(True); peer.offchip_write_credit_grant(True);
    endrule
    rule reserve_local (cycle > 2000 && reserved < fromInteger(valueOf(SETS)) && !lease_pending);
        rmu.pmu_in_req_space[0].put(pack(msgReqSpace(0, 1)));
        lease_pending <= True;
    endrule
    rule receive_lease;
        let raw <- rmu.pmu_out_rsp_space[0].get;
        PMURspSpaceMsg rsp = unpack(raw);
        if (!isValid(rsp.body)) $fatal(1, "FAIL local lease reservation denied");
        reserved <= reserved + 1;
        lease_pending <= False;
    endrule
    mkConnection(rmu.pmu_out_req_space[3], peer.pmu_in_req_space[2]);
    mkConnection(peer.pmu_out_req_space[2], rmu.pmu_in_req_space[3]);
    mkConnection(rmu.pmu_out_rsp_space[3], peer.pmu_in_rsp_space[2]);
    mkConnection(peer.pmu_out_rsp_space[2], rmu.pmu_in_rsp_space[3]);
    mkConnection(rmu.pmu_out_dealloc[3], peer.pmu_in_dealloc[2]);
    mkConnection(peer.pmu_out_dealloc[2], rmu.pmu_in_dealloc[3]);
    mkConnection(rmu.pmu_out_upd[3], peer.pmu_in_upd[2]);
    mkConnection(peer.pmu_out_upd[2], rmu.pmu_in_upd[3]);
    mkConnection(rmu.pmu_out_req_data[3], peer.pmu_in_req_data[2]);
    mkConnection(peer.pmu_out_req_data[2], rmu.pmu_in_req_data[3]);
    rule to_peer;
        let raw <- rmu.pmu_noc_out.get;
        PMUNocMsg message = unpack(raw);
        peer.pmu_noc_in.put(raw);
        if (message.operation != NocData && message.operation != NocAccumAck) begin
            if (requests == 0) update_start <= cycle;
            requests <= requests + 1;
        end
    endrule
    rule from_peer (!returning);
        let raw <- peer.pmu_noc_out.get;
        PMUNocMsg message = unpack(raw);
        if (message.operation == NocAccumAck) begin
            acknowledgements <= acknowledgements + 1;
            if (reverse_completions) begin
                Bit#(2) slot = truncate(pack(buffered));
                replies[slot] <= raw;
                buffered <= buffered + 1;
                if (buffered == 3 || acknowledgements + 1 == expectedRequests()) returning <= True;
            end else begin
                rmu.pmu_noc_in.put(raw);
                released <= released + 1;
                if (released + 1 == expectedRequests()) update_finish <= cycle;
            end
        end else rmu.pmu_noc_in.put(raw);
    endrule
    rule reverse_reply (returning);
        Bit#(2) slot = truncate(pack(buffered - 1));
        rmu.pmu_noc_in.put(replies[slot]);
        buffered <= buffered - 1;
        released <= released + 1;
        if (released + 1 == expectedRequests()) update_finish <= cycle;
        if (buffered == 1) returning <= False;
    endrule
    rule token_loop; ins[1].enq(outs[0].first); outs[0].deq; endrule
    rule output_check;
        ChannelMessage cm = unpack(outs[1].first); outs[1].deq;
        if (cm.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Tile .tile) begin
            Tile expected = scalar_to_tile(unpack(truncate(pack((received + 1) * copies))));
            if (received >= 4 || released != expectedRequests() || tile != expected
                    || st != (received == 3 ? 2 : 0) || tst != 0) begin
                $display("MISMATCH output=%0d tile=%h expected=%h st=%0d released=%0d", received, tile, expected, st, released);
                errors <= errors + 1;
            end
            received <= received + 1;
        end else if (cm.body matches tagged Tag_EndToken) begin
            if (ended || received != 4) errors <= errors + 1;
            ended <= True;
        end else begin $display("FAIL unexpected output message"); errors <= errors + 1; end
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        if (d != 3) begin
            rule req; let x <- rmu.pmu_out_req_space[d].get; endrule
            if (d != 0) begin rule rsp; let x <- rmu.pmu_out_rsp_space[d].get; endrule end
            rule dealloc; let x <- rmu.pmu_out_dealloc[d].get; endrule
            rule upd; let x <- rmu.pmu_out_upd[d].get; endrule
            rule load; let x <- rmu.pmu_out_req_data[d].get; endrule
        end
        if (d != 2) begin
            rule preq; let x <- peer.pmu_out_req_space[d].get; endrule
            rule prsp; let x <- peer.pmu_out_rsp_space[d].get; endrule
            rule pdealloc; let x <- peer.pmu_out_dealloc[d].get; endrule
            rule pupd; let x <- peer.pmu_out_upd[d].get; endrule
            rule pload; let x <- peer.pmu_out_req_data[d].get; endrule
        end
    end
    rule drain_no; no.deq; endrule
    rule drain_pno; pno.deq; endrule
    rule watchdog (cycle == 30000);
        $fatal(1, "FAIL full window timeout requests=%0d replies=%0d released=%0d output=%0d", requests, acknowledgements, released, received);
    endrule
    mkAutoFSM(seq
        action
            let force_arg <- $test$plusargs("force"); force_end <= force_arg;
            let four <- $test$plusargs("copies4"); copies <= four ? 4 : 3;
        endaction
        await(reserved == fromInteger(valueOf(SETS)));
        id <= tagged Valid gid;
        rmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint: 0, passthrough: False, rank: 2,
            data_input_idx: 0, token_input_idx: 1, token_output_idx: 0, data_output_idx: 1,
            storage_limit: 4096, evict_priority: tagged Invalid, accum_rank: tagged Valid 5,
            repeat_cfg: RepeatConfig {count: 0, rank: 2, promotes: False},
            parallel: tagged Valid ParallelConfig {n: 4, m: 1, rows_per_mgroup: 1, cols_per_chunk: 1, mode: Blocked_To_Linear},
            accum_reduces_t_st_level: False, token_promotes_t_st_level: False });
        while (sent < 4 * copies) action
            StopToken st = sent % 4 == 3 ? (sent + 1 == 4 * copies && !force_end ? 5 : 4) : 2;
            Tile tile = scalar_to_tile(unpack(truncate(pack(sent % 4 + 1))));
            ins[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 0), id: gid}));
            sent <= sent + 1;
        endaction
        ins[0].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        await(ended);
        delay(16);
        action
            rmu.print_stats();
            if (errors != 0 || received != 4 || requests != expectedRequests() || released != expectedRequests())
                $fatal(1, "FAIL full window errors=%0d requests=%0d released=%0d", errors, requests, released);
            if (reverse_completions)
                $display("PASS full window requests=%0d reverse_replies=%0d outputs=%0d", requests, released, received);
            else
                $display("PASS issuer timing requests=%0d replies=%0d outputs=%0d update_cycles=%0d", requests, released, received, update_finish - update_start + 1);
        endaction
    endseq);
endmodule

endpackage
