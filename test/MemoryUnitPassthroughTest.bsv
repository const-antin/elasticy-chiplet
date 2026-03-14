import TestBase::*;
import ReconfigurableMemoryUnit::*;
import CPMUGrid::*;
import PMU::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Vector::*;

module mkMemoryUnitPassthroughTest(Test);

    Vector#(NUM_PMUS_Y, Vector#(NUM_PMUS_X, PMU_IFC)) pmus <- mkCPMUGrid;

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) fifos_in <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) fifos_out <- replicateM(mkFIFOF);
    
    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 });
    let memory_unit <- mkMemoryUnit(fifos_in, fifos_out, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));

    rule tk_loopback;
        ChannelMessage tk = unpack(fifos_out[1].first);
        let {data, st, stage, endt} = tk.body.Tag_Inner;
        let x = tuple4(data, st, 0, endt);
        $display("tk_loopback: ", fshow(x));
        fifos_in[1].enq(pack(ChannelMessage { body: tagged Tag_Inner x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 }));
        fifos_out[1].deq;
    endrule 

    Reg#(UInt#(32)) gen_ctr <- mkReg(0);
    Reg#(UInt#(32)) recv_ctr <- mkReg(0);

    UInt#(32) num_tiles = 128;

    mkAutoFSM(
        seq 
            action 
                let x <- memory_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096
                });
                $display("x: ", fshow(x));
            endaction 
            action 
                memory_unit.set_default_config();
            endaction 
            par 
                seq 
                    while (gen_ctr < (num_tiles >> 1))
                        seq
                            action
                                Tile data = extend(pack(gen_ctr));
                                StopToken st = gen_ctr + 1 == num_tiles ? 1 : 0;
                                InnerPosition stage = 0;
                                EndToken endt = 0;
                                let x = tuple4(tagged Tag_Tile data, st, stage, endt);
                                fifos_in[0].enq(pack(ChannelMessage { body: tagged Tag_Inner x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 }));
                                gen_ctr <= gen_ctr + 1;
                                $display("generated tile: ", fshow(x));
                            endaction 
                        endseq 
                    action 
                        let x <- memory_unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
                            rank: 1,
                            data_input_idx: 0,
                            token_input_idx: 1,
                            token_output_idx: 1,
                            data_output_idx: 0,
                            storage_limit: 4096
                        });
                        my_id <= tagged Valid GlobalPortID { sid: StreamID { id: 5, compute_type: ComputeType_PMU }, pid: 1 };
                    endaction 
                    action
                        memory_unit.set_default_config();
                    endaction 
                    while (gen_ctr < num_tiles)
                        seq
                            action
                                Tile data = extend(pack(gen_ctr));
                                StopToken st = gen_ctr + 1 == num_tiles ? 1 : 0;
                                EndToken endt = 0;
                                let x = tuple3(tagged Tag_Tile data, st, endt);
                                fifos_in[0].enq(pack(ChannelMessage { body: tagged Tag_Data x, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 }));
                                gen_ctr <= gen_ctr + 1;
                                $display("generated tile: ", fshow(x));
                            endaction 
                        endseq 
                    action 
                        fifos_in[0].enq(pack(ChannelMessage { body: tagged Tag_Divider, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }, ctr: 0 }));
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
