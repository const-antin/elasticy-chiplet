import AddressStream::*;
import AddressStreamFile::*;
import Configs::*;
import Parameters::*;
import GetPut::*;
import FIFOF::*;
import StmtFSM::*;
import Vector::*;

(* synthesize *)
module mkAddressStreamFileTest(Empty);
    FIFOF#(AddressRequest) requests <- mkFIFOF;
    FIFOF#(Tile) replies <- mkFIFOF;
    let memory <- mkAddressStreamFile(toGet(requests), toPut(replies));
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles == 1000) $fatal(1, "file adapter timeout");
    endrule
    AddressStreamCfg cfg = defaultAddressStreamCfg();
    cfg.file_path_id = 126; cfg.bits_per_beat = 64;
    mkAutoFSM(seq
        action
            let f <- $fopen("126.hex", "w");
            $fwrite(f, "0000000000000011\n0000000000000022\n0000000000000044\n");
            $fclose(f);
        endaction
        memory.configure(tagged Valid cfg);
        requests.enq(AddressRequest {address: 8, bits: 64, data: 0, write: False});
        action
            if (replies.first != 'h22) $fatal(1, "base address ignored");
            replies.deq;
        endaction
        requests.enq(AddressRequest {address: 8, bits: 64, data: 'h33, write: True});
        await(!requests.notEmpty && memory.idle);
        requests.enq(AddressRequest {address: 8, bits: 64, data: 0, write: False});
        action
            if (replies.first != 'h33) $fatal(1, "addressed write failed");
            replies.deq;
        endaction
        requests.enq(AddressRequest {address: 16, bits: 64, data: 0, write: False});
        action
            if (replies.first != 'h44) $fatal(1, "write damaged following word");
            replies.deq;
        endaction
        requests.enq(AddressRequest {address: 0, bits: 64, data: 0, write: False});
        action
            if (replies.first != 'h11) $fatal(1, "write damaged preceding word");
            replies.deq;
        endaction
        action
            let f <- $fopen("124.hex", "w");
            $fwrite(f, "deadbeef00112233445566778899aabb\n");
            $fclose(f);
            AddressStreamCfg c = cfg; c.file_path_id = 124; c.bits_per_beat = 128;
            memory.configure(tagged Valid c);
        endaction
        requests.enq(AddressRequest {address: 0, bits: 128, data: 0, write: False});
        action
            if (replies.first != 'hdeadbeef00112233445566778899aabb) $fatal(1, "selector high bits lost");
            replies.deq;
        endaction
        action
            let f <- $fopen("125.hex", "w");
            $fwrite(f, "00000003\n00000001\n");
            $fclose(f);
        endaction
        action
            Vector#(8, Bool) ragged = replicate(False); ragged[0] = True;
            ReconfigurableIOUnitConfig legacy = tagged Tag_AR_Linear AR_LinearCfg {
                output_idx: 0, tensor_shape: replicate(0), out_shape: replicate(0), stride: replicate(0),
                transposed: False, file_path_id: -1, ragged: ragged, ragged_file_path_id: 125};
            let resolved <- resolveAddressStreamConfig(legacy);
            if (!isValid(resolved) || fromMaybe(?, resolved).ragged_extents[0] != 3 || fromMaybe(?, resolved).ragged_extents[1] != 1)
                $fatal(1, "legacy ragged file ignored");
            for (Integer i=2; i<64; i=i+1)
                if (fromMaybe(?, resolved).ragged_extents[i] != fromInteger(i+1))
                    $fatal(1, "legacy ragged EOF changed default extent %0d", i);
            $display("PASS AddressStreamFile addressed read/write/selector width/ragged table");
        endaction
    endseq);
endmodule
