package SelectGenProbe;
import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import ReconfigurableIOUnit::*;
(* synthesize *) module mkSelectGenProbe(Empty);
    let source <- mkMetaDataGen(0);
    Reg#(Bool) initialized <- mkReg(False);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle+1;
        if(cycle==100000) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule initialize (!initialized);
        Vector#(8, UInt#(32)) shape = replicate(0); shape[0]=32;
        if (phase == 1) begin shape[0]=4; shape[1]=8; end
        if (phase == 2) begin shape[1]=1; shape[2]=1; end
        source.set_new_config(tagged Valid (tagged Tag_MetaDataGen MetaDataGenCfg {
            output_idx:0,tensor_shape:shape,file_path_id:90}), StreamID {id:0,compute_type:ComputeType_IO});
        initialized <= True;
    endrule
    rule consume(initialized && cycle % 3 != 0);
        let bits = source.send.dataout;
        if (bits matches tagged Valid .b) begin
            ChannelMessage msg = unpack(b);
            source.send.ack;
            case(msg.body) matches
                tagged Tag_Data {.value,.st,.tst}: begin
                    case(value) matches
                        tagged Tag_Tile .tile: begin
                            $display("VALUE i=%0d value=%0h st=%0d",count,tile,st);
                            StopToken expectedSt = (count == 31) ? 1 : 0;
                            if (phase == 1) expectedSt = (count == 31) ? 2 : ((count % 8 == 7) ? 1 : 0);
                            if (phase == 2) expectedSt = (count == 31) ? 3 : 2;
                            if (st != expectedSt) begin
                                $display("FAIL stop token count=%0d st=%0d",count,st); $finish(1);
                            end
                            if(tile != zeroExtend(pack(count))) begin
                                $display("FAIL metadata file value differs from source npy"); $finish(1);
                            end
                        end
                    endcase
                    count <= count+1;
                end
                tagged Tag_EndToken: begin
                    if(count != 32) begin $display("FAIL count=%0d",count); $finish(1); end
                    if (phase == 2) begin
                        $display("PASS metadata values, three shapes, reconfiguration and backpressure");
                        $finish(0);
                    end
                    phase <= phase + 1;
                    count <= 0;
                    initialized <= False;
                end
            endcase
        end
    endrule
endmodule
endpackage
