package MatmulThreeBufferConfigTest;
import Parameters::*;
import Configs::*;
import Reconfigurable_Any::*;
import Vector::*;

// Check the instruction envelope and identity accessors for the new group.
(* synthesize *)
module mkMatmulThreeBufferConfigTest(Empty);
    rule check;
        ReconfigurableMATMUL_2BUF_1BUF_Config cfg = unpack(0);
        cfg.id = StreamID { id: 7, compute_type: ComputeType_MMU };
        cfg.order_index = 3;
        cfg.placement = tagged Valid Location { x: 1, y: 1 };
        let instruction = toReconfigurableAnyConfig(cfg);
        Bit#(8192) encoded = zeroExtend(pack(instruction));
        AnyGroupConfig decoded = unpack(truncate(encoded));
        if (getStreamID(decoded) != cfg.id || getOrderIndex(decoded) != 3 || getPlacement(decoded) != cfg.placement)
            $fatal(1, "MMU configuration identity did not survive encoding");
        $display("PASS MMU three-buffer instruction encoding: group=%0d bits, any=%0d bits", valueOf(SizeOf#(ReconfigurableMATMUL_2BUF_1BUF_Config)), valueOf(SizeOf#(AnyGroupConfig)));
        $finish(0);
    endrule
endmodule
endpackage
