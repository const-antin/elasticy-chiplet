package AddressImageHarness;
import AddressStreamFile::*;
(* synthesize *)
module mkAddressImageHarness(Empty);
    Reg#(UInt#(3)) index <- mkReg(0);
    Reg#(Bool) reading <- mkReg(False);
    Int#(32) id = case (index)
        0: 511; 1: 512; 2: 5350; default: 2147483647;
    endcase;
    rule write_image (!reading);
        let f <- openAddressImage(id, True);
        $fwrite(f, "%08h\n", pack(id));
        $fclose(f);
        reading <= True;
    endrule
    rule read_image (reading);
        let f <- openAddressImage(id, False);
        Bit#(32) value = 0;
        for (Integer i=0; i<8; i=i+1) begin
            let ch <- $fgetc(f);
            Bit#(4) digit = truncate(pack(ch <= 57 ? ch-48 : ch-87));
            value = (value << 4) | zeroExtend(digit);
        end
        $fclose(f);
        if (value != pack(id)) $fatal(1, "file ID aliased or data changed");
        if (index == 3) begin
            $display("ADDRESS_IMAGE_SUCCESS");
            $finish(0);
        end
        index <= index + 1;
        reading <= False;
    endrule
endmodule
endpackage
