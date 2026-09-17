import TestBase::*;
import ReconfigurableMemoryUnit::*;
import OffChipCredit::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Vector::*;

module mkMemoryUnitPassthroughTest(Test);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) fifos_in <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkFIFOF);
    
    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 });
    let memory_unit <- mkMemoryUnit(fifos_in, fifos_out, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));

    // A lone PMU always gets its off-chip credits (no bandwidth contention to arbitrate).
    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_offchip_credits;
        memory_unit.offchip_read_credit_grant(True);
        memory_unit.offchip_write_credit_grant(True);
    endrule

    rule tk_loopback;
        ChannelMessage tk = unpack(fifos_out[1].first);
        let {data, st, endt, tst} = tk.body.Tag_Data;
        let x = tuple4(data, st, endt, tst);
        $display("tk_loopback: ", fshow(x));
        fifos_in[1].enq(pack(ChannelMessage { body: tagged Tag_Data x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }}));
        fifos_out[1].deq;
    endrule 

    Reg#(UInt#(32)) gen_ctr <- mkReg(0);
    Reg#(UInt#(32)) recv_ctr <- mkReg(0);

    UInt#(32) num_tiles = 128;

    mkAutoFSM(
        seq 
            action 
                let x <- memory_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                    passthrough: False,
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096, accum_reduces_t_st_level: False, token_promotes_t_st_level: False,
                    evict_priority: tagged Invalid, accum_rank: tagged Invalid,
                    repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
                    parallel: tagged Invalid
                });
                $display("x: ", fshow(x));
            endaction 
            action 
            endaction 
            par 
                seq 
                    while (gen_ctr < (num_tiles >> 1))
                        seq
                            action
                                Tile data = extend(pack(gen_ctr));
                                StopToken st = gen_ctr + 1 == num_tiles ? 1 : 0;
                                EndToken endt = 0;
                                let x = tuple4(tagged Tag_Tile data, st, endt, 0);
                                fifos_in[0].enq(pack(ChannelMessage { body: tagged Tag_Data x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }}));
                                gen_ctr <= gen_ctr + 1;
                                $display("generated tile: ", fshow(x));
                            endaction 
                        endseq 
                    action 
                        let x <- memory_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                            passthrough: False,
                            rank: 1,
                            data_input_idx: 0,
                            token_input_idx: 1,
                            token_output_idx: 1,
                            data_output_idx: 0,
                            storage_limit: 4096, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
                        });
                        my_id <= tagged Valid GlobalPortID { sid: StreamID { id: 5, compute_type: ComputeType_PMU }, pid: 1 };
                    endaction 
                    action
                    endaction 
                    while (gen_ctr < num_tiles)
                        seq
                            action
                                Tile data = extend(pack(gen_ctr));
                                StopToken st = gen_ctr + 1 == num_tiles ? 1 : 0;
                                EndToken endt = 0;
                                let x = tuple4(tagged Tag_Tile data, st, endt, 0);
                                fifos_in[0].enq(pack(ChannelMessage { body: tagged Tag_Data x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }}));
                                gen_ctr <= gen_ctr + 1;
                                $display("generated tile: ", fshow(x));
                            endaction 
                        endseq 
                    action 
                        fifos_in[0].enq(pack(ChannelMessage { body: tagged Tag_Divider, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }}));
                    endaction 
                endseq 
                while (recv_ctr < num_tiles)
                    seq
                        action
                            ChannelMessage tk = unpack(fifos_out[0].first);
                            fifos_out[0].deq;
                            recv_ctr <= recv_ctr + 1;
                            $display("received tile: ", fshow(tk));
                        endaction 
                    endseq 
            endpar 
        endseq 
    );
endmodule
