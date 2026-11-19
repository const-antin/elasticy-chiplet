import SynthBSV_PMU::*;
import MemoryBackendIfc::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import GetPut::*;

(* synthesize *)
module mkPMUSharedCapacityTest(Empty);
    let dut <- mkSynthBSV_PMU(0, 0, 0, 4);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(3)) producer <- mkReg(0);
    Reg#(UInt#(3)) consumer <- mkReg(0);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) full_checked <- mkReg(False);
    Reg#(Bool) output_stalls <- mkReg(False);
    rule options (cycle == 0);
        let value <- $test$plusargs("output-stalls");
        output_stalls <= value;
    endrule
    function UInt#(32) lengthFor(UInt#(3) k);
        return k == 0 ? 1024 : (k == 1 ? 2048 : (k == 2 ? 0 : 17));
    endfunction
    function Tile pattern(UInt#(3) k, UInt#(32) i);
        Vector#(TDiv#(SizeOf#(Tile),64), Bit#(64)) words = newVector;
        for (Integer j=0; j<valueOf(TDiv#(SizeOf#(Tile),64)); j=j+1)
            words[j] = (zeroExtend(pack(k)) << 56) ^ (zeroExtend(pack(i)) << 16) ^ fromInteger(j*733+19);
        return pack(words);
    endfunction
    rule credits;
        dut.offchip_read_credit_grant(False);
        dut.offchip_write_credit_grant(False);
    endrule
    rule tick;
        cycle <= cycle+1;
        if (cycle > 20000) $fatal(1, "shared PMU timeout");
        if (dut.shared_stream.occupied > 1024) $fatal(1, "physical capacity exceeded");
    endrule
    rule begin_input (producer < 4 && phase == 0);
        dut.shared_stream.begin_stream;
        phase <= 1;
    endrule
    rule write_input (producer < 4 && phase == 1 && sent < lengthFor(producer));
        dut.shared_stream.put_tile.put(PMUTaggedTile {t: pattern(producer,sent),
            st: truncate(sent), t_st: 0, et: 0});
        sent <= sent+1;
        $display("CAP_STORE cycle=%0d context=%0d index=%0d occupied=%0d",cycle,producer,sent,dut.shared_stream.occupied);
    endrule
    rule close_input (producer < 4 && phase == 1 && sent == lengthFor(producer));
        dut.shared_stream.close_stream;
        producer <= producer+1;
        sent <= 0;
        phase <= 0;
    endrule
    rule check_full (cycle == 1900);
        if (dut.shared_stream.occupied != 1024 || producer != 1 || sent != 0)
            $fatal(1, "B wrote into full PMU or A failed to fill it");
        full_checked <= True;
        $display("CAP_FULL occupied=1024 b_accepted=0");
    endrule
    rule read_output (cycle >= 2000 && (!output_stalls || cycle % 17 >= 3) && consumer < 4);
        let tile <- dut.shared_stream.get_tile.get;
        if (tile.t != pattern(consumer,received) || tile.st != truncate(received)
            || tile.t_st != 0 || tile.et != 0 || received >= lengthFor(consumer))
            $fatal(1, "overwrite, duplicate or cross-context payload");
        $display("CAP_OUT cycle=%0d context=%0d index=%0d occupied=%0d",cycle,consumer,received,dut.shared_stream.occupied);
        received <= received+1;
    endrule
    rule read_end (cycle >= 2000 && (!output_stalls || cycle % 17 >= 3) && consumer < 4 && dut.shared_stream.end_ready);
        dut.shared_stream.retire_end;
        if (received != lengthFor(consumer)) $fatal(1, "early End");
        received <= 0;
        consumer <= consumer+1;
    endrule
    rule finish (consumer == 4);
        if (!full_checked || producer != 4 || dut.shared_stream.occupied != 0)
            $fatal(1, "missing completion or leaked occupancy");
        $display("PASS SHARED_CAPACITY frames=1024 data_tiles=3089 ends=4 bits=%0d",valueOf(SizeOf#(Tile)));
        $finish(0);
    endrule
endmodule
