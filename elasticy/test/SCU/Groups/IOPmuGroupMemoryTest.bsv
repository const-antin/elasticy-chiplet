import Reconfigurable_IO_3META_PMU::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import StmtFSM::*;

// Compile with ADDRESS_STREAM_EXTERNAL_MEMORY. This exercises the real
// embedded scheduler while the always-enabled credit snapshot is running.
(* synthesize *)
module mkIOPmuGroupMemoryTest(Empty);
    let dut <- mkReconfigurableIO_3META_PMU(Location {x: 1, y: 0}, Location {x: 0, y: 2}, 0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule tick;
        cycles <= cycles + 1;
        if (cycles == 20000) $fatal(1, "IO group configuration/memory timeout");
    endrule
    rule grants;
        dut.offchip_read_credit_grant(dut.offchip_read_credit_wanted);
        dut.offchip_write_credit_grant(dut.offchip_write_credit_wanted);
    endrule
    AddressStreamCfg c = defaultAddressStreamCfg();
    c.shape[7] = 1; c.bits_per_beat = 64; c.base = 72;
    BufferizeConfig b = unpack(0);
    b.data_input_idx = 0;
    b.data_output_idx = 0;
    b.token_input_idx = 1;
    b.token_output_idx = 1;
    b.rank = 1;
    b.storage_limit = 16;
    b.passthrough = True;
    ReconfigurableIO_3META_PMU_Config cfg = ReconfigurableIO_3META_PMU_Config {
        io1: tagged Valid tagged Tag_AddressStream c,
        pmu1: tagged Valid tagged Tag_Bufferize b,
        mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
        id: StreamID {id: 0, compute_type: ComputeType_IO}, ready: True,
        targets: replicate(tagged Invalid),
        placement: tagged Valid Location {x: 1, y: 0}, order_index: 0};
    mkAutoFSM(seq
        dut.write_config(cfg, True);
        dut.start;
        action
            let req <- dut.memory_requests.get;
            if (req.address != 72 || req.bits != 64 || req.write)
                $fatal(1, "IO group memory configuration corrupted");
        endaction
        dut.memory_responses.put(42);
        await(dut.is_finished);
        $display("PASS IO -> 3 Meta -> PMU memory response and hardware completion");
    endseq);
endmodule
