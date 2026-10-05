import Vector::*;
import FIFOF::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import CachePMU::*;
import MemoryBackendIfc::*;
import CacheTypes::*;
import L2Cache::*;
import L2Banked::*;
import ClientServer::*;
import Configs::*;
import PMUTypes::*;
import CommitIfc::*;
import FShow::*;

// Parallel blocked-to-linear: 16 inputs, 16 outputs, delayed standalone End.
// Default delay 512 closes after all matrix outputs have retired.
// Use +sweep with +d001/+d002/.../+d128 to select another delay, including zero.
// Timed stimuli do not add a combinational scheduling dependency from the
// output acknowledgment back into data input presentation. Each run must
// preserve the payload and produce exactly one data End and one reference End.
(* synthesize *)
module mkCacheParallelEndRetirementTest(Empty);
    CachePMU_IFC cache_pmu <- mkCachePMU(0, 0, replicate(False), 0);
    MemoryBackendIfc pmu = cache_pmu.pmu;
    Bit#(4) bankConfig = 0;
    Bit#(8) missConfig = 0;
    L2Cache#(8,8,32,2,1) l2 <- mkBankedL2Cache(bankConfig,missConfig,4);
    rule to_l2;
        let req <- cache_pmu.toL2.request.get;
        l2.fromL1[0].request.put(req);
    endrule
    rule from_l2;
        let rsp <- l2.fromL1[0].response.get;
        cache_pmu.toL2.response.put(rsp);
    endrule
    FIFOF#(ChannelMessageBits) refs <- mkFIFOF;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) linear_to_blocked <- mkReg(False);
    Reg#(Bool) two_matrices <- mkReg(False);
    Reg#(Bool) repeat_twice <- mkReg(False);
    Reg#(Bool) stall_output <- mkReg(False);
    UInt#(6) input_tiles = two_matrices ? 32 : 16;
    UInt#(7) expected_tiles = zeroExtend(input_tiles) * (repeat_twice ? 2 : 1);
    Reg#(UInt#(32)) close_cycle <- mkReg(512);
    rule set_close_cycle (cycle == 0);
        let linear <- $test$plusargs("linear"); linear_to_blocked <= linear;
        let two <- $test$plusargs("two"); two_matrices <= two;
        let rep <- $test$plusargs("repeat2"); repeat_twice <= rep;
        let stall <- $test$plusargs("stall"); stall_output <= stall;
        let d1 <- $test$plusargs("d001");
        let d2 <- $test$plusargs("d002");
        let d4 <- $test$plusargs("d004");
        let d8 <- $test$plusargs("d008");
        let d16 <- $test$plusargs("d016");
        let d32 <- $test$plusargs("d032");
        let d64 <- $test$plusargs("d064");
        let d128 <- $test$plusargs("d128");

        let sweep <- $test$plusargs("sweep");
        close_cycle <= (sweep ? 0 : 512)
            + (d1 ? 1 : 0)
            + (d2 ? 2 : 0)
            + (d4 ? 4 : 0)
            + (d8 ? 8 : 0)
            + (d16 ? 16 : 0)
            + (d32 ? 32 : 0)
            + (d64 ? 64 : 0)
            + (d128 ? 128 : 0);
    endrule
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) sent <- mkReg(False);
    Reg#(UInt#(6)) sent_count <- mkReg(0);
    Reg#(UInt#(32)) last_input_cycle <- mkReg(0);
    Reg#(Bool) sent_end <- mkReg(False);
    Reg#(Bool) got_data <- mkReg(False);
    Reg#(UInt#(7)) output_count <- mkReg(0);
    Reg#(Bool) got_end <- mkReg(False);
    Reg#(Bool) got_ref_end <- mkReg(False);
    Reg#(UInt#(32)) data_cycle <- mkReg(0);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};

    rule grants;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    for (Integer i=0; i<valueOf(NUM_DIRS); i=i+1) begin
        rule drain_space; let v <- pmu.out_req_space[i].get; endrule
        rule drain_rsp; let v <- pmu.out_rsp_space[i].get; endrule
        rule drain_dealloc; let v <- pmu.out_dealloc[i].get; endrule
        rule drain_upd; let v <- pmu.out_upd[i].get; endrule
        rule drain_req; let v <- pmu.out_req_data[i].get; endrule
    end
    rule drain_noc; let v <- pmu.noc_out.get; endrule
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule timeout (cycle > 3000);
        pmu.print_stats;
        $display("FAIL: End retirement timeout case=%0d configured=%0d sent=%0d data=%0d data_end=%0d ref_end=%0d in_count=%0d out_count=%0d", 0, configured, sent, got_data, got_end, got_ref_end, sent_count, output_count);
        $finish(1);
    endrule
    rule configure (!configured && cycle > 0);
        pmu.reconfigure(tagged Valid 2, tagged Valid 4, tagged Invalid,
            repeat_twice ? 2 : 0, 2, False, tagged Valid ParallelConfig {
                n: 2, m: 2, rows_per_mgroup: 2, cols_per_chunk: 2,
                mode: linear_to_blocked ? Linear_To_Blocked : Blocked_To_Linear }, False, False, False);
        configured <= True;
        $display("CONFIG case=%0d cycle=%0d",0,cycle);
        sent <= False; sent_end <= False; got_data <= False;
        got_end <= False; got_ref_end <= False;
    endrule
    function StopToken inputStop(UInt#(6) n);
        if (linear_to_blocked) return n % 16 == 15 ? 2 : n % 4 == 3 ? 1 : 0;
        else return n % 16 == 15 ? 4 : n % 8 == 7 ? 3 : n % 4 == 3 ? 2 : n % 2 == 1 ? 1 : 0;
    endfunction
    rule offer_data (configured && !sent);
        pmu.data_in.datain(pack(ChannelMessage {body:tagged Tag_Data tuple3(
            tagged Tag_Tile 0, inputStop(sent_count), 0),id:gid}));
    endrule
    rule accept_data (configured && !sent && pmu.data_in.accept);
        sent_count <= sent_count + 1;
        if (sent_count + 1 == input_tiles) begin sent <= True; last_input_cycle <= cycle; end
    endrule
    Bool end_ready = configured && sent && !sent_end &&
        cycle >= last_input_cycle + 1 + close_cycle;
    rule offer_end (end_ready);
        pmu.data_in.datain(pack(ChannelMessage {body:tagged Tag_EndToken,id:gid}));
    endrule
    rule accept_end (end_ready && pmu.data_in.accept);
        sent_end <= True;
        $display("END_ACCEPT case=%0d cycle=%0d",0,cycle);
    endrule
    rule capture_ref (pmu.token_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        if (cm.body matches tagged Tag_Data {.d,.st,.tst} &&& d matches tagged Tag_Ref {.addr,.*})
            cm.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr,True),st,tst);
        if (cm.body matches tagged Tag_EndToken) begin
            if (got_ref_end) begin $display("FAIL duplicate ref End"); $finish(1); end
            got_ref_end <= True;
        end
        refs.enq(pack(cm));
        pmu.token_out.ack;
    endrule
    rule replay_ref (refs.notEmpty);
        pmu.token_in.datain(refs.first);
    endrule
    rule retire_ref (refs.notEmpty && pmu.token_in.accept);
        refs.deq;
    endrule
    rule consume ((!stall_output || cycle % 7 < 3) &&& pmu.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        pmu.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d,.st,.tst}: begin
                if (output_count >= expected_tiles || d != tagged Tag_Tile 0) begin
                    $display("FAIL payload/count case=%0d: ",0,fshow(cm)); $finish(1);
                end
                output_count <= output_count + 1;
                if (output_count + 1 == expected_tiles) got_data <= True;
                data_cycle <= cycle;
                $display("DATA_ACK case=%0d cycle=%0d",0,cycle);
            end
            tagged Tag_EndToken: begin
                if (output_count != expected_tiles || got_end || !sent_end) begin $display("FAIL duplicate/early End outputs=%0d expected=%0d sent_end=%0d", output_count, expected_tiles, pack(sent_end)); $finish(1); end
                got_end <= True;
            end
            default: begin $display("FAIL unexpected data output"); $finish(1); end
        endcase
    endrule
    rule complete (configured && got_end && got_ref_end && !refs.notEmpty);
        $display("PASS: parallel PMU End retirement close_cycle=%0d data_cycle=%0d tiles=%0d",close_cycle,data_cycle,output_count);
        $finish(0);
    endrule
endmodule
