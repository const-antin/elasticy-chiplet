// TODO: Make everything work in fifo order. I think this should immediately work as long as I emit the token earlier. 
    // I already have the logic necessary to make sure i don't read data that hasn't been stored (untested)

package PMU;

import FIFO::*;
import FIFOF::*;
import Types::*;
import Vector::*;
import RegFile::*;
import ConfigReg::*;
import BankedMemory::*;
import Parameters::*;
import SetFreeList::*;
import SetUsageTracker::*;
import Unwrap::*;
import Operation::*;
import StmtFSM::*;
import GetPut::*;

import "BDPI" function ActionValue#(Bit#(TileBits))          cpp_pmu_get_data_tile        (UInt#(32) id);
import "BDPI" function ActionValue#(StopToken)               cpp_pmu_get_data_st          (UInt#(32) id);
import "BDPI" function ActionValue#(Ref_Inner)               cpp_pmu_get_token_ref        (UInt#(32) id);
import "BDPI" function ActionValue#(StopToken)               cpp_pmu_get_token_st         (UInt#(32) id);
import "BDPI" function ActionValue#(Bool)                    cpp_pmu_get_token_deallocate (UInt#(32) id);
import "BDPI" function Action                                cpp_pmu_pop_token            (UInt#(32) id);

import "BDPI" function ActionValue#(void)                            cpp_pmu_put_data        (UInt#(32) id, Bit#(TileBits) a, StopToken stop_token, Int#(32) put_size);
import "BDPI" function ActionValue#(void)                            cpp_pmu_put_token       (UInt#(32) id, Ref_Inner a, StopToken stop_token, Bit#(32) deallocate);

import "BDPI" function Bool                                          cpp_pmu_put_data_ready  (UInt#(32) id);
import "BDPI" function Bool                                          cpp_pmu_put_token_ready (UInt#(32) id);
import "BDPI" function Bool                                          cpp_pmu_get_data_ready  (UInt#(32) id);
import "BDPI" function Bool                                          cpp_pmu_get_token_ready (UInt#(32) id);

import "BDPI" function Action                                        cpp_pmu_set_rank (UInt#(32) id, StopToken rank);

module mkPMU#(
    UInt#(32) id,
    StopToken rank,
    Vector#(2, GetS#(ChannelMessage)) inputs,
    Vector#(2, Put#(ChannelMessage)) outputs
) (Empty);

    Reg#(Bool) init <- mkReg(False);

    GetS#(ChannelMessage) data_in = inputs[0];
    GetS#(ChannelMessage) token_in = inputs[1];
    Put#(ChannelMessage) token_out = outputs[0];
    Put#(ChannelMessage) data_out = outputs[1];

    rule set if (!init);
        init <= True;
        cpp_pmu_set_rank(id, rank);
    endrule

    rule endtoken_loop if (data_in.first matches tagged Tag_EndToken &&& !cpp_pmu_get_token_ready(id));
        enq(token_out, data_in.first, "PMU endtoken_loop", id, 0, 0);
        data_in.deq;
    endrule

    rule endtoken_loop_2 if (token_in.first matches tagged Tag_EndToken &&& !cpp_pmu_get_data_ready(id));
        enq(data_out, token_in.first, "PMU endtoken_loop_2", id, 0, 1);
        token_in.deq;
    endrule

    rule put_data_into_cpp if (cpp_pmu_put_data_ready(id) &&& data_in.first matches tagged Tag_Data {.d, .st});
        let t = pack(d.Tag_Tile);
        cpp_pmu_put_data(id, t, st, fromInteger(valueOf(TileBits)));
        data_in.deq;
    endrule 

    rule put_token_into_cpp if (cpp_pmu_put_token_ready(id) &&& token_in.first matches tagged Tag_Data {.d, .st});
        $display("Put token of st: %d", st);
        cpp_pmu_put_token(id, pack(tpl_1(d.Tag_Ref)), st, extend(pack(tpl_2(d.Tag_Ref))));
        token_in.deq;
    endrule

    rule get_token_from_cpp if (cpp_pmu_get_token_ready(id));
        let ref_bits <- cpp_pmu_get_token_ref(id);
        Ref_Inner r_i = pack(ref_bits);
        let st <- cpp_pmu_get_token_st(id);
        let deallocate <- cpp_pmu_get_token_deallocate(id);
        cpp_pmu_pop_token(id);
        Data r = tagged Tag_Ref tuple2(r_i, deallocate);

        enq(token_out, tagged Tag_Data tuple2(r, st), "PMU get_token_from_cpp", id, 0, 0);
    endrule

    rule get_data_from_cpp if (cpp_pmu_get_data_ready(id));
        let st <- cpp_pmu_get_data_st(id);
        let tile_bits <- cpp_pmu_get_data_tile(id);

        enq(data_out, tagged Tag_Data tuple2(tagged Tag_Tile pack(tile_bits), st), "PMU get_data_from_cpp", id, 0, 1);
    endrule
endmodule


module mkCPMUTest (Empty);
    Vector#(2, FIFO#(ChannelMessage)) in_fifos <- replicateM(mkFIFO);
    Vector#(2, FIFO#(ChannelMessage)) out_fifos <- replicateM(mkFIFO);

    let cPMU <- mkPMU(0, 1, map(fifoToGetS, in_fifos), map(fifoToPut, out_fifos));

    mkAutoFSM (
        par
            repeat(1)
                seq
                action 
                    in_fifos[0].enq(tagged Tag_Data tuple2(tagged Tag_Tile 0, 0));
                    $display("put 0");
                endaction 
                action 
                    in_fifos[0].enq(tagged Tag_Data tuple2(tagged Tag_Tile 1, 0));
                    $display("put 1");
                endaction 
                action 
                    in_fifos[0].enq(tagged Tag_Data tuple2(tagged Tag_Tile 2, 0));
                    $display("put 2");
                endaction 
                action 
                    in_fifos[0].enq(tagged Tag_Data tuple2(tagged Tag_Tile 3, 1));
                    $display("put 3");
                endaction 
                action
                    in_fifos[0].enq(tagged Tag_EndToken);
                endaction 
                endseq
                seq
                action
                    let tk = out_fifos[0].first;
                    let inner = tpl_1(tk.Tag_Data);
                    let mostinner = tpl_2(inner.Tag_Ref);
                    inner = tagged Tag_Ref (tuple2(tpl_1(inner.Tag_Ref), False));
                    tk = tagged Tag_Data tuple2(inner, tpl_2(tk.Tag_Data) + 1);
                    in_fifos[1].enq(tk);
                    $display("PMU looping ", fshow(tk));
                endaction 
                repeat(2)
                    action
                        in_fifos[1].enq(out_fifos[0].first);
                        $display("PMU looping ", fshow(out_fifos[0].first));
                        out_fifos[0].deq;
                    endaction 
                endseq
            while (True)
                action
                    let c = out_fifos[1].first;
                    out_fifos[1].deq;
                    $display("PMU output: ", fshow(c));
                    if (c == tagged Tag_EndToken) begin 
                        $finish(0);
                    end 
                endaction 
        endpar 
    );
endmodule

endpackage
