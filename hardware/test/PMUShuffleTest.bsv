package PMUShuffleTest;

import BSV_PMU::*;
import CommitIfc::*;
import PMUTypes::*;
import Parameters::*;
import Types::*;
import Vector::*;
import RegFile::*;
import StmtFSM::*;
import GetPut::*;
import Connectable::*;
import FIFOF::*;
import PMUShuffleWrapper::*;

// File-driven checks let one hardware build run many independent fixtures.
// Records are {t_st[3:0], st[3:0], payload[127:0]}; payloads are zero-extended
// to the hardware Tile. Config words: inputs, masks, outputs, ranks/buckets
// (logical rank bits 7:0, physical rank 23:16, bucket count 31:24),
// input-gap period, output-gap period, spill flags, expected mask count, index offset.
// Mask records are {t_st[3:0], st[3:0], global_mask[511:0]}.
module mkShuffleTest#(Bool use_neighbor, Bool use_wrapper)(Empty);
    Vector#(NUM_DIRS, Bool) neighbors = replicate(False);
    neighbors[3] = use_neighbor;
    BSV_PMU_IFC pmu;
    if (use_wrapper) pmu <- mkShuffleWrapper(neighbors);
    else pmu <- mkBSV_PMU(0, 0, neighbors, 0);
    Reg#(UInt#(32)) neighbor_stores <- mkReg(0);
    Reg#(Bool) neighbor_offchip <- mkReg(False);
    Reg#(Bool) local_offchip <- mkReg(False);
    rule observe_offchip;
        if (pmu.offchip_write_credit_wanted) local_offchip <= True;
    endrule
    if (use_neighbor) begin
        Vector#(NUM_DIRS, Bool) reverse_neighbors = replicate(False);
        reverse_neighbors[2] = True;
        let neighbor <- mkBSV_PMU(1, 0, reverse_neighbors, 0);
        mkConnection(pmu.out_req_space[3], neighbor.in_req_space[2]);
        mkConnection(neighbor.out_req_space[2], pmu.in_req_space[3]);
        mkConnection(pmu.out_rsp_space[3], neighbor.in_rsp_space[2]);
        mkConnection(neighbor.out_rsp_space[2], pmu.in_rsp_space[3]);
        mkConnection(pmu.out_upd[3], neighbor.in_upd[2]);
        mkConnection(neighbor.out_upd[2], pmu.in_upd[3]);
        mkConnection(pmu.out_req_data[3], neighbor.in_req_data[2]);
        mkConnection(pmu.out_accum_ack[3], neighbor.in_accum_ack[2]);
        mkConnection(neighbor.out_req_data[2], pmu.in_req_data[3]);
        mkConnection(neighbor.out_accum_ack[2], pmu.in_accum_ack[3]);
        mkConnection(pmu.out_dealloc[3], neighbor.in_dealloc[2]);
        mkConnection(neighbor.out_dealloc[2], pmu.in_dealloc[3]);
        // Match the production PMU NoC's bus and destination queues. Link
        // updates use the separate mesh and can overtake buffered payloads.
        FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
        FIFOF#(PMUNocBits) noc_dst <- mkSizedFIFOF(8);
        mkConnection(toGet(noc_bus), toPut(noc_dst));
        mkConnection(toGet(noc_dst), neighbor.noc_in);
        rule route_neighbor_store;
            let raw <- pmu.noc_out.get;
            noc_bus.enq(raw);
            PMUNocMsg message = unpack(raw);
            if (!message.is_load) neighbor_stores <= neighbor_stores + 1;
        endrule
        mkConnection(neighbor.noc_out, pmu.noc_in);
        rule observe_neighbor_offchip;
            if (neighbor.offchip_write_credit_wanted) neighbor_offchip <= True;
        endrule
        rule neighbor_credits;
            neighbor.offchip_read_credit_grant(True);
            neighbor.offchip_write_credit_grant(True);
        endrule
    end
    RegFile#(Bit#(16), Bit#(136)) inputs <- mkRegFileLoad("shuffle_input.hex", 0, 65535);
    RegFile#(Bit#(16), Bit#(520)) masks <- mkRegFileLoad("shuffle_masks.hex", 0, 65535);
    RegFile#(Bit#(16), Bit#(136)) expected <- mkRegFileLoad("shuffle_expected.hex", 0, 65535);
    RegFile#(Bit#(16), Bit#(168)) expected_masks <- mkRegFileLoad("shuffle_expected_masks.hex", 0, 65535);
    Reg#(UInt#(32)) masks_received <- mkReg(0);
    Reg#(UInt#(32)) allowed_outputs <- mkReg(0);
    Reg#(Bool) mask_end_received <- mkReg(False);
    RegFile#(Bit#(1), Bit#(288)) cfg <- mkRegFileLoad("shuffle_config.hex", 0, 0);
    Bit#(288) config_word = cfg.sub(0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) indexed <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) running <- mkReg(False);
    Reg#(Bool) data_end <- mkReg(False);
    Reg#(Bool) index_end <- mkReg(False);
    Reg#(Bool) round_done <- mkReg(False);
    Reg#(Bool) second_round <- mkReg(False);
    Reg#(UInt#(32)) first_out <- mkReg(0);
    Reg#(UInt#(32)) last_out <- mkReg(0);
    Reg#(UInt#(32)) first_in <- mkReg(0);
    Reg#(UInt#(32)) last_in <- mkReg(0);
    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    rule tick;
        cycle <= cycle + 1;
    endrule
    rule watchdog (cycle == 2000000);
        $display("FAIL shuffle timeout sent=%0d masks=%0d received=%0d", sent, indexed, received);
        pmu.print_stats;
        $finish(1);
    endrule
    rule credits;
        pmu.offchip_read_credit_grant(True);
        pmu.offchip_write_credit_grant(True);
    endrule
    mkAutoFSM(seq
        pmu.reconfigure(tagged Valid (truncate(unpack(config_word[119:112]))), tagged Valid 1,
            tagged Invalid, 0, 0, False, tagged Invalid, False, False, False);
        pmu.configure_shuffle(truncate(unpack(config_word[127:96])), unpack(config_word[127:120]),
            truncate(unpack(config_word[287:256])));
        running <= True;
        await(round_done);
        running <= False;
        action
            sent <= 0;
            indexed <= 0;
            received <= 0;
            masks_received <= 0;
            allowed_outputs <= 0;
            mask_end_received <= False;
            data_end <= False;
            index_end <= False;
        endaction
        pmu.reconfigure(tagged Valid (truncate(unpack(config_word[119:112]))), tagged Valid 1,
            tagged Invalid, 0, 0, False, tagged Invalid, False, False, False);
        pmu.configure_shuffle(truncate(unpack(config_word[127:96])), unpack(config_word[127:120]),
            truncate(unpack(config_word[287:256])));
        running <= True;
        await(False);
    endseq);

    rule drive_data (running && !data_end && (config_word[159:128] == 0 || pack(cycle) % config_word[159:128] != 0));
        Bit#(136) record = inputs.sub(truncate(pack(sent)));
        ChannelMessage message = ChannelMessage { id: gid, body: tagged Tag_EndToken };
        if (sent < unpack(config_word[31:0]))
            message.body = tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(record[127:0]),
                unpack(record[131:128]), unpack(record[135:132]));
        pmu.data_in.datain(pack(message));
    endrule
    rule accept_data (running && pmu.data_in.accept);
        if (sent == unpack(config_word[31:0])) data_end <= True;
        else begin
            if (sent == 0) first_in <= cycle;
            last_in <= cycle;
            sent <= sent + 1;
        end
    endrule
    rule drive_mask (running && !index_end);
        ChannelMessage message = ChannelMessage { id: gid, body: tagged Tag_EndToken };
        if (indexed < unpack(config_word[63:32]))
            begin
            Bit#(520) record = masks.sub(truncate(pack(indexed)));
            message.body = tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(record[511:0]), unpack(record[515:512]), unpack(record[519:516]));
        end
        pmu.token_in.datain(pack(message));
    endrule
    rule accept_mask (running && pmu.token_in.accept);
        if (indexed == unpack(config_word[63:32])) index_end <= True;
        else indexed <= indexed + 1;
    endrule
    rule receive_mask (running && cycle % 7 != 0 &&& pmu.token_out.dataout matches tagged Valid .raw);
        ChannelMessage message = unpack(raw);
        if (message.body matches tagged Tag_Data {.payload, .st, .t_st}
                &&& payload matches tagged Tag_Tile .tile) begin
            Bit#(168) gold = expected_masks.sub(truncate(pack(masks_received)));
            if (masks_received >= unpack(config_word[255:224]) || tile != zeroExtend(gold[127:0])
                || pack(st) != gold[131:128] || pack(t_st) != gold[135:132]) begin
                $display("FAIL shuffle bucket mask=%0d actual=%h st=%0d t_st=%0d expected=%h", masks_received, tile, st, t_st, gold);
                $finish(1);
            end
            allowed_outputs <= unpack(gold[167:136]);
            masks_received <= masks_received + 1;
        end else if (message.body matches tagged Tag_EndToken) begin
            if (masks_received != unpack(config_word[255:224])) begin
                $display("FAIL shuffle short bucket masks");
                $finish(1);
            end
            mask_end_received <= True;
        end else begin
            $display("FAIL shuffle unexpected bucket mask");
            $finish(1);
        end
        pmu.token_out.ack;
    endrule
    rule receive_data (running && (config_word[191:160] == 0 || pack(cycle) % config_word[191:160] != 0)
            &&& pmu.data_out.dataout matches tagged Valid .raw);
        ChannelMessage message = unpack(raw);
        // The production wrapper buffers the two outputs independently. Its
        // data end may be visible in the same cycle as the stalled mask end.
        Bool wait_for_index_end = False;
        if (message.body matches tagged Tag_EndToken)
            wait_for_index_end = !mask_end_received;
        if (!wait_for_index_end) begin
            if (message.body matches tagged Tag_Data {.payload, .st, .t_st}
                    &&& payload matches tagged Tag_Tile .tile) begin
                Bit#(136) gold = expected.sub(truncate(pack(received)));
                if (received >= allowed_outputs) begin
                    $display("FAIL shuffle data arrived before bucket mask");
                    $finish(1);
                end
                if (received >= unpack(config_word[95:64]) || tile != zeroExtend(gold[127:0])
                    || pack(st) != gold[131:128] || pack(t_st) != gold[135:132]) begin
                    $display("FAIL shuffle output=%0d actual=%h st=%0d t_st=%0d expected=%h", received, tile, st, t_st, gold);
                    $finish(1);
                end
                if (received == 0) first_out <= cycle;
                last_out <= cycle;
                received <= received + 1;
            end else if (message.body matches tagged Tag_EndToken) begin
                if (!mask_end_received || received != unpack(config_word[95:64])) begin
                    $display("FAIL shuffle short output %0d", received);
                    $finish(1);
                end
                if ((config_word[192] == 1 && neighbor_stores == 0)
                    || (config_word[193] == 1 && !local_offchip && !neighbor_offchip)) begin
                    $display("FAIL shuffle required spill path was not exercised");
                    $finish(1);
                end
                if (second_round) begin
                    $display("PASS shuffle inputs=%0d outputs=%0d first=%0d last=%0d", sent, received, first_out, cycle);
                    $display("SHUFFLE_TIMING input_first=%0d input_last=%0d output_first=%0d output_last=%0d", first_in, last_in, first_out, last_out);
                    $display("SHUFFLE_SPILL neighbor_stores=%0d local_offchip=%0d neighbor_offchip=%0d", neighbor_stores, local_offchip, neighbor_offchip);
                    $finish(0);
                end else begin
                    round_done <= True;
                    second_round <= True;
                end
            end else begin
                $display("FAIL shuffle unexpected output");
                $finish(1);
            end
            pmu.data_out.ack;
        end
    endrule
endmodule

module mkPMUShuffleTest(Empty);
    let test <- mkShuffleTest(False, False);
endmodule

module mkPMUShuffleNeighborTest(Empty);
    let test <- mkShuffleTest(True, False);
endmodule

module mkPMUShuffleWrapperTest(Empty);
    let test <- mkShuffleTest(False, True);
endmodule
endpackage
