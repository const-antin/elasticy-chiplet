import SpecialFIFOs::*;
import NeighborInterconnect::*;
import SynthNeighborMesh::*;
import ModernHeteroSystemImports::*;
import Assert::*;
import PMUSpillPort::*;
import PMUTypes::*;
import Connectable::*;
import ReconfigurableMemoryUnit::*;
import Reconfigurable_IO_3META_PMU::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import StmtFSM::*;
import HandshakeTypes::*;
import InterconnectTypes::*;
import CommitIfc::*;

// Memory subsystem of the production grid_n=2 fabric: all 28 physical PMUs,
// production endpoint coordinates/control links and the production XY mesh.
// Compute pipelines are idle and omitted; the IO PSG is instantiated in full.
module mkIdleCapacityPMU#(Integer x,Integer y,Bit#(4) flags)(PMUSpillEndpoint);
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) ins<-replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) outs<-replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) id<-mkReg(tagged Invalid);
    let pmu<-mkMemoryUnit(ins,outs,id,fromInteger(x),fromInteger(y),0,unpack(flags));
    interface bfs_out_req_space=pmu.pmu_out_req_space;
    interface bfs_out_rsp_space=pmu.pmu_out_rsp_space;
    interface bfs_out_dealloc=pmu.pmu_out_dealloc;
    interface bfs_out_upd=pmu.pmu_out_upd;
    interface bfs_out_accum_ack=pmu.pmu_out_accum_ack;
    interface bfs_out_req_data=pmu.pmu_out_req_data;
    interface bfs_in_req_space=pmu.pmu_in_req_space;
    interface bfs_in_rsp_space=pmu.pmu_in_rsp_space;
    interface bfs_in_dealloc=pmu.pmu_in_dealloc;
    interface bfs_in_upd=pmu.pmu_in_upd;
    interface bfs_in_accum_ack=pmu.pmu_in_accum_ack;
    interface bfs_in_req_data=pmu.pmu_in_req_data;
    interface bfs_noc_out=pmu.pmu_noc_out;
    interface bfs_noc_in=pmu.pmu_noc_in;
    method Action print_pmu_stats=pmu.print_stats;
    method Bool offchip_read_credit_wanted=pmu.offchip_read_credit_wanted;
    method Bool offchip_write_credit_wanted=pmu.offchip_write_credit_wanted;
    method Action offchip_read_credit_grant(Bool g)=pmu.offchip_read_credit_grant(g);
    method Action offchip_write_credit_grant(Bool g)=pmu.offchip_write_credit_grant(g);
    method Bool has_remote_output=pmu.has_remote_output;
    method Action set_spill_origin(PMUCoord x,PMUCoord y,Bit#(NUM_DIRS) flags)=pmu.set_spill_origin(x,y,flags);
    method Bool all_outputs_end_token_dequeued=pmu.all_outputs_end_token_dequeued;
endmodule
(* synthesize *)
module mkIOPrefetchGrid2CapacityTest(Empty);
    staticAssert(valueOf(GRID_N)==2 && valueOf(NUM_SPILL_ENDPOINTS)==28,"grid_n=2 needs 28 PMU endpoints");
    staticAssert(valueOf(FIFO_MAX_ENTRIES)>28*1024,"logical leases must not cap physical grid capacity");
    Integer n=valueOf(GRID_N);
    function Integer spill_x(Integer e);
        if (e < valueOf(NUM_PMU)) begin
            Integer y = e / valueOf(NUM_PMUS_X);
            return 3 * (e % valueOf(NUM_PMUS_X)) + ((y % 2 == 0 && y < 2 * n) ? 2 : 1);
        end
`ifdef CHIPLET_IO_PMU
        else if (e >= valueOf(NUM_PMU) + 3*valueOf(NUM_MMU)) begin
            Integer i = e - valueOf(NUM_PMU) - 3*valueOf(NUM_MMU);
            return i < n ? 3*i : (i < 2*n ? 2 : 3*(i-2*n)+2);
        end
`endif
        else begin
            Integer m = (e - valueOf(NUM_PMU)) / 3;
            Integer b = (e - valueOf(NUM_PMU)) % 3;
            return 3 * (m % n) + (b == 1 ? 1 : 0);
        end
    endfunction
    function Integer spill_y(Integer e);
        if (e < valueOf(NUM_PMU)) return e / valueOf(NUM_PMUS_X);
`ifdef CHIPLET_IO_PMU
        else if (e >= valueOf(NUM_PMU) + 3*valueOf(NUM_MMU)) begin
            Integer i = e - valueOf(NUM_PMU) - 3*valueOf(NUM_MMU);
            return (i >= n && i < 2*n) ? 2*(i-n)+1 : 2*n;
        end
`endif
        else begin
            Integer m = (e - valueOf(NUM_PMU)) / 3;
            Integer b = (e - valueOf(NUM_PMU)) % 3;
            return 2 * (m / n) + (b == 2 ? 1 : 0);
        end
    endfunction
    function Integer spill_slot(Integer x, Integer y);
        Integer found = -1;
        for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1)
            if (spill_x(e) == x && spill_y(e) == y) found = e;
        return found;
    endfunction
    function Bit#(4) spill_flags(Integer e);
        Integer x = spill_x(e); Integer y = spill_y(e);
        return {pack(x + 1 < valueOf(NEIGHBOR_WIDTH) && spill_slot(x+1,y) >= 0),
                pack(x > 0 && spill_slot(x-1,y) >= 0),
                pack(y > 0 && spill_slot(x,y-1) >= 0),
                pack(y + 1 < valueOf(NEIGHBOR_HEIGHT) && spill_slot(x,y+1) >= 0)};
    endfunction

    Integer source=valueOf(NUM_PMU)+3*valueOf(NUM_MMU);
    let dut<-mkReconfigurableIO_3META_PMU(Location{x:1,y:0},Location{x:fromInteger(spill_x(source)),y:fromInteger(spill_y(source))},spill_flags(source));
    Vector#(NUM_SPILL_ENDPOINTS,PMUSpillEndpoint) mesh_units=newVector;
    NeighborMeshIfc#(NEIGHBOR_WIDTH,NEIGHBOR_HEIGHT) mesh<-mkNeighborMesh_PMUGrid;
    for(Integer e=0;e<valueOf(NUM_SPILL_ENDPOINTS);e=e+1) begin
        if(e==source) mesh_units[e]=dut.spill_port;
        else mesh_units[e]<-mkIdleCapacityPMU(spill_x(e),spill_y(e),spill_flags(e));
        mkConnection(mesh_units[e].bfs_noc_out,mesh.inject[spill_y(e)][spill_x(e)]);
        mkConnection(mesh.eject[spill_y(e)][spill_x(e)],mesh_units[e].bfs_noc_in);
        rule grants;
            if(e!=source) begin
                mesh_units[e].offchip_read_credit_grant(True);
                mesh_units[e].offchip_write_credit_grant(True);
            end
            if(mesh_units[e].offchip_read_credit_wanted || mesh_units[e].offchip_write_credit_wanted)
                $fatal(1,"unexpected off-chip spill/reload endpoint=%0d",e);
        endrule
    end
    for (Integer y = 0; y < valueOf(NEIGHBOR_HEIGHT); y = y + 1) begin
        for (Integer x = 0; x < valueOf(NEIGHBOR_WIDTH); x = x + 1) begin
            Integer e = spill_slot(x,y);
            for (Integer axis = 0; axis < 2; axis = axis + 1) begin
                Integer nx = x + (axis == 0 ? 1 : 0);
                Integer ny = y + (axis == 1 ? 1 : 0);
                Integer other = spill_slot(nx,ny);
                Integer dir = axis == 0 ? 3 : 0;
                Integer rev = axis == 0 ? 2 : 1;
                if (nx < valueOf(NEIGHBOR_WIDTH) && ny < valueOf(NEIGHBOR_HEIGHT) && e >= 0 && other >= 0) begin
                    mkConnection(mesh_units[e].bfs_out_req_space[dir], mesh_units[other].bfs_in_req_space[rev]);
                    mkConnection(mesh_units[other].bfs_out_req_space[rev], mesh_units[e].bfs_in_req_space[dir]);
                    mkConnection(mesh_units[e].bfs_out_rsp_space[dir], mesh_units[other].bfs_in_rsp_space[rev]);
                    mkConnection(mesh_units[other].bfs_out_rsp_space[rev], mesh_units[e].bfs_in_rsp_space[dir]);
                    mkConnection(mesh_units[e].bfs_out_dealloc[dir], mesh_units[other].bfs_in_dealloc[rev]);
                    mkConnection(mesh_units[other].bfs_out_dealloc[rev], mesh_units[e].bfs_in_dealloc[dir]);
                    mkConnection(mesh_units[e].bfs_out_upd[dir], mesh_units[other].bfs_in_upd[rev]);
                    mkConnection(mesh_units[e].bfs_out_accum_ack[dir], mesh_units[other].bfs_in_accum_ack[rev]);
                    mkConnection(mesh_units[other].bfs_out_upd[rev], mesh_units[e].bfs_in_upd[dir]);
                    mkConnection(mesh_units[other].bfs_out_accum_ack[rev], mesh_units[e].bfs_in_accum_ack[dir]);
                    mkConnection(mesh_units[e].bfs_out_req_data[dir], mesh_units[other].bfs_in_req_data[rev]);
                    mkConnection(mesh_units[other].bfs_out_req_data[rev], mesh_units[e].bfs_in_req_data[dir]);
                end
            end
        end
    end
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) use_meta <- mkReg(False);
    Reg#(Bool) response_stalls <- mkReg(False);
    Reg#(Bool) output_stalls <- mkReg(False);
    Reg#(Bool) started <- mkReg(False);
    Reg#(Bool) a_connected <- mkReg(False);
    Reg#(Maybe#(UInt#(32))) a_end <- mkReg(tagged Invalid);
    Reg#(Bool) b_read_before_a_end <- mkReg(False);
    Reg#(Bool) checked_hold <- mkReg(False);
    Reg#(UInt#(32)) last_request_cycle<-mkReg(0);
    Reg#(UInt#(32)) release_cycle<-mkReg(0);
    Vector#(3, Reg#(UInt#(32))) requests <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) ends <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) first_read <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) last_read <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) first_out <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) last_out <- replicateM(mkReg(0));
    FIFOF#(AddressRequest) memory <- mkSizedFIFOF(4);

    function UInt#(32) lengthFor(UInt#(2) k);
        return k == 0 ? 1024 : (k == 1 ? 32768 : 1024);
    endfunction

    function ReconfigurableIO_3META_PMU_Config configFor(UInt#(2) k);
        PortID input_port = k == 1 ? 3 : (k == 2 ? 1 : 0);
        PortID pmu_port = input_port;
        PortID output_port = zeroExtend(k) + 1;
        AddressStreamCfg c = defaultAddressStreamCfg();
        c.direction = tagged Read {output_idx: input_port};
        c.shape[7] = lengthFor(k); c.stride[7] = 512;
        c.base = (zeroExtend(k) + 1) * 33554432; c.bits_per_beat = 4096;
        BufferizeConfig b = unpack(0);
        b.data_input_idx = pmu_port; b.data_output_idx = k == 1 && use_meta ? 3 : output_port;
        b.token_input_idx = 0; b.token_output_idx = 0;
        b.rank = 1; b.storage_limit = 32768;
        b.passthrough = True;
        b.repeat_cfg = RepeatConfig {count: 1, rank: 1, promotes: False};
        Vector#(NUM_PORTS, Maybe#(TargetLoc)) targets = replicate(tagged Invalid);
        targets[output_port] = tagged Valid TargetLoc {
            gpid: GlobalPortID {sid: StreamID {id: 41 + zeroExtend(k), compute_type: ComputeType_PMU}, pid: zeroExtend(k)},
            location: Location {x: 2 + unpack(zeroExtend(pack(k))), y: 1}};
        return ReconfigurableIO_3META_PMU_Config {
            io1: tagged Valid tagged Tag_AddressStream c,
            pmu1: tagged Valid tagged Tag_Bufferize b,
            // B also changes the metadata pipeline and physical input lane.
            mu1: k == 1 && use_meta ? tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {
                input_idx: 3, output_idx: 2, num_repeats: 1} : tagged Invalid,
            mu2: tagged Invalid, mu3: tagged Invalid,
            id: StreamID {id: zeroExtend(k), compute_type: ComputeType_IO},
            ready: True, targets: targets,
            placement: tagged Valid Location {x:1,y:0}, order_index: zeroExtend(k)};
    endfunction

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 2000000) $fatal(1, "IO double buffer timeout");
    endrule

    rule credits;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
        // Input transport is immediately quiescent: isolate local turnover.
        // Output remains independently busy until A's final End is accepted.
        Bool idle = !a_connected || isValid(a_end);
        dut.context_transport_idle(True, idle);
    endrule

    rule watchdog (cycle > 2000000); $fatal(1,"neighbor capacity timeout"); endrule
    rule read_memory (started);
        let req <- dut.memory_requests.get;
        UInt#(2) k = truncate((req.address / 33554432) - 1);
        if (req.write || req.bits != 4096 || k > 2
            || req.address != (zeroExtend(k)+1)*33554432 + zeroExtend(requests[k])*512
            || requests[k] >= lengthFor(k))
            $fatal(1, "wrong/duplicate memory request");
        memory.enq(req);
        requests[k] <= requests[k]+1;last_request_cycle<=cycle;
        if (requests[k] == 0) first_read[k] <= cycle;
        last_read[k] <= cycle;
        if (k == 1 && !isValid(a_end)) b_read_before_a_end <= True;
        let trace_ticks <- $time;
        $display("DB_READ cycle=%0d config=%0d index=%0d", trace_ticks/10, k, requests[k]);
    endrule
    function Tile pattern(UInt#(64) address);
        Vector#(TDiv#(SizeOf#(Tile),64), Bit#(64)) words = newVector;
        for (Integer i=0; i<valueOf(TDiv#(SizeOf#(Tile),64)); i=i+1)
            words[i] = pack(address) ^ fromInteger((11400714819323198485 * (i+1)) % 18446744073709551616);
        return pack(words);
    endfunction

    rule reply_memory (!response_stalls || cycle % 5 != 1);
        let req = memory.first;
        memory.deq;
        dut.memory_responses.put(pattern(req.address));
        UInt#(2) k = truncate((req.address / 33554432)-1);
        let trace_ticks <- $time;
        $display("MIB_RESPONSE cycle=%0d config=%0d",trace_ticks/10,k);
    endrule

    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        FIFOF#(RequestChannel) handshake_requests <- mkFIFOF;
        rule capture_handshake;
            let rq <- dut.public_output_handshakes[p].get_next_request_to_scheduler;
            handshake_requests.enq(rq);
        endrule
        rule reply_handshake;
            let rq = handshake_requests.first;
            handshake_requests.deq;
            if (rq matches tagged Tag_Request .r) begin
                dut.public_output_handshakes[p].put_response(tagged Tag_Response Response {
                    request: r, location: r.target_location});
                if (r.request_id.sid.id == 41) a_connected <= True;
                if (r.request_id.sid.id == 42) begin
                    if (!isValid(a_end) || cycle < fromMaybe(0, a_end))
                        $fatal(1, "B output reconfigured before A transport closed");
                end
            end
        endrule
        rule consume (started && checked_hold && cycle >= release_cycle && (!output_stalls || cycle%17>=3));
            let out = dut.sends[p].dataout;
            ChannelMessage cm = unpack(out.data);
            UInt#(2) k = truncate(cm.id.sid.id - 41);
            // Check destination, per-context lane and strict context order.
            if (cm.id.sid.id < 41 || cm.id.sid.id > 43
                || cm.id.sid.compute_type != ComputeType_PMU
                || cm.id.pid != zeroExtend(k) || fromInteger(p) != k+1
                || out.x != 2 + unpack(zeroExtend(pack(k))) || out.y != 1
                || (k > 0 && ends[k-1] != 1) || ends[k] != 0)
                $fatal(1, "mixed SID/target/order or data after End");
            dut.sends[p].ack;
            let trace_ticks <- $time;
            case (cm.body) matches
                tagged Tag_Data {.data, .st, .tst}: begin
                    Tile expected = pattern((UInt#(64)'(zeroExtend(k))+1)*33554432 + zeroExtend(received[k])*512);
                    StopToken expected_st = (received[k]+1 == lengthFor(k) ? 1 : 0) + (k == 1 && use_meta ? 1 : 0);
                    if (data != tagged Tag_Tile expected || st != expected_st || tst != 0
                        || received[k] >= lengthFor(k))
                        $fatal(1, "payload/stop/count mismatch config=%0d index=%0d st=%0d", k, received[k], st);
                    if (received[k] == 0) first_out[k] <= cycle;
                    last_out[k] <= cycle;
                    received[k] <= received[k]+1;
                    $display("DB_OUT cycle=%0d config=%0d index=%0d", trace_ticks/10, k, received[k]);
                end
                tagged Tag_EndToken: begin
                    if (received[k] != lengthFor(k)) $fatal(1, "early End");
                    ends[k] <= ends[k]+1;
                    if (k == 0) a_end <= tagged Valid cycle;
                    $display("DB_END cycle=%0d config=%0d", trace_ticks/10, k);
                end
                default: $fatal(1, "unexpected output message");
            endcase
        endrule
    end

    rule check_blocked_window (!checked_hold && cycle>20000 && cycle-last_request_cycle>=8192 && !memory.notEmpty);
        if (dut.is_finished || received[0] != 0 || ends[0] != 0)
            $fatal(1, "premature completion during blocked output");
        if (!b_read_before_a_end || requests[1] == 0 || requests[1] >= 32768)
            $fatal(1, "B did not backpressure at full distributed PMU");
        if (requests[2] != 0) $fatal(1, "third configuration overwrote live bank");
        if(requests[0]+requests[1]+requests[2]>28*1024)
            $fatal(1,"capacity exceeds installed physical SRAM");
        release_cycle<=cycle+1024;
        $display("GRID_RELEASE cycle=%0d",cycle+1024);
        for(Integer e=0;e<valueOf(NUM_SPILL_ENDPOINTS);e=e+1) mesh_units[e].print_pmu_stats;
        checked_hold <= True;
        $display("MIB_HOLD cycle=%0d a_reads=%0d b_reads=%0d c_reads=%0d", cycle, requests[0], requests[1], requests[2]);
    endrule

    rule progress(cycle%10000==0);
        $display("GRID_PROGRESS cycle=%0d reads=%0d outputs=%0d",cycle,requests[0]+requests[1]+requests[2],received[0]+received[1]+received[2]);
    endrule
    mkAutoFSM(seq
        action
            for(Integer e=0;e<valueOf(NUM_SPILL_ENDPOINTS);e=e+1)
                $display("GRID_ENDPOINT e=%0d x=%0d y=%0d flags=%0d source=%0d",e,spill_x(e),spill_y(e),spill_flags(e),e==source);
            let s <- $test$plusargs("meta"); use_meta <= s;
            let l <- $test$plusargs("response-stalls"); response_stalls <= l;
            let o <- $test$plusargs("output-stalls"); output_stalls <= o;
            $display("MIB_WIDTH tile_bits=%0d message_bits=%0d config_bits=%0d physical_frames=1024 lanes=%0d",
                valueOf(SizeOf#(Tile)),valueOf(SizeOf#(ChannelMessage)),
                valueOf(SizeOf#(ReconfigurableIO_3META_PMU_Config)),valueOf(NUM_PORTS));
            if (valueOf(SizeOf#(Tile)) != 4096) $fatal(1,"test requires true 512-byte tiles");
        endaction
        dut.write_config(configFor(0), True);
        dut.write_config(configFor(1), True);
        dut.write_config(configFor(2), True);
        dut.start;
        started <= True;
        await(dut.is_finished);
        action
            if (!checked_hold) $fatal(1, "test completed before hold assertion");
            for (Integer k = 0; k < 3; k = k+1) begin
                if (ends[k] != 1 || received[k] != lengthFor(fromInteger(k))
                    || requests[k] != lengthFor(fromInteger(k)))
                    $fatal(1, "missing output or End at completion");
                $display("MIB_BENCH_COUNTER_INTERVAL config=%0d read_start=%0d read_end=%0d output_start=%0d output_end=%0d",
                    k, first_read[k], last_read[k], first_out[k], last_out[k]);
            end
            $display("PASS IO_PREFETCH_GRID2 meta=%0d cycles=%0d overlap=%0d", pack(use_meta), cycle, pack(b_read_before_a_end));
        endaction
        delay(12000);
        action
            for(Integer e=0;e<valueOf(NUM_SPILL_ENDPOINTS);e=e+1) mesh_units[e].print_pmu_stats;
        endaction
        $finish(0);
    endseq);
endmodule
