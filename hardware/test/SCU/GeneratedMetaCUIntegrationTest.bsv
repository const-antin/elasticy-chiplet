import Types::*;
import Parameters::*;
import Configs::*;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import PackedConfigs::*;
import Reconfigurable_Any::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableScalarUnit::*;

// The entire PackedConfigs package is emitted by the Rust packed codegen pass.
// Execute its Counter -> AccumRetile edge using the real FIFO wrappers and the
// emitted target route. This bypasses the fabric and instruction scheduler.
module mkGeneratedMetaCUIntegrationTest(Empty);
    function CounterConfig counterConfig();
        case (config_0.mu1) matches
            tagged Valid (tagged Tag_Counter .c): return c;
            default: return ?;
        endcase
    endfunction
    function AccumRetileConfig accumConfig();
        case (config_1.cu1) matches
            tagged Valid (tagged Tag_AccumRetile .c): return c;
            default: return ?;
        endcase
    endfunction
    let counter = counterConfig;
    let accum = accumConfig;
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) muInputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) muOutputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) cuInputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) cuOutputs <- replicateM(mkFIFOF);
    Reg#(Maybe#(GlobalPortID)) muID <- mkReg(tagged Valid GlobalPortID {sid: config_0.id, pid: 0});
    Reg#(Maybe#(GlobalPortID)) cuID <- mkReg(tagged Valid GlobalPortID {sid: config_1.id, pid: 0});
    let mu <- mkReconfigurableMetaUnit(muInputs, muOutputs, muID, 0);
    let cu <- mkReconfigurableComputeUnit(cuInputs, cuOutputs, cuID, 1);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) transferred <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles > 300) begin $display("FAIL generated MU/CU timeout"); $finish(1); end
    endrule
    // Stall the generated edge, exercising the MU's retained offer before CU
    // accumulation, and independently delay the CU consumer below.
    rule route(cycles > 2 && !(cycles >= 7 && cycles < 15));
        ChannelMessage msg = unpack(muOutputs[counter.output_idx].first);
        let target = fromMaybe(?, config_0.targets[counter.output_idx]);
        msg.id = target.gpid;
        cuInputs[target.gpid.pid].enq(pack(msg));
        muOutputs[counter.output_idx].deq;
        transferred <= transferred + 1;
    endrule
    Tile expected = 0;
    for (Integer r = 0; r < valueOf(TILE_SIZE); r = r + 1)
        expected = expected | (fromInteger(r) << (r * valueOf(TILE_SIZE) * valueOf(SizeOf#(Scalar))));
    mkAutoFSM(seq
        action
            if (valueOf(TILE_SIZE) != 16 || counter.max != 16 || accum.rank != 1 ||
                !isValid(config_0.targets[counter.output_idx]) ||
                fromMaybe(?, config_0.targets[counter.output_idx]).gpid != GlobalPortID {sid: config_1.id, pid: accum.input_idx}) begin
                $display("FAIL generated graph route or parameters"); $finish(1);
            end
            // Typecheck and inspect actual generated fields for every migrated
            // cfgtype and both extraction axes, including empty MU/CU slots.
            case (config_2.cu1) matches
                tagged Valid (tagged Tag_RetileStreamify .c): if (!c.split_row || c.filter_mask) begin $display("FAIL row extraction config"); $finish(1); end
                default: begin $display("FAIL row extraction tag"); $finish(1); end
            endcase
            case (config_9.cu1) matches
                tagged Valid (tagged Tag_RetileStreamify .c): if (c.split_row || c.filter_mask) begin $display("FAIL col extraction config"); $finish(1); end
                default: begin $display("FAIL col extraction tag"); $finish(1); end
            endcase
            case (config_3.cu1) matches
                tagged Valid (tagged Tag_RowWiseAppend .c): if (c.row_rank != 1 || c.tensor_idx == c.vector_idx || c.tensor_idx == c.index_idx || c.vector_idx == c.index_idx) begin $display("FAIL row append config"); $finish(1); end
                default: begin $display("FAIL row append tag"); $finish(1); end
            endcase
            case (config_4.cu1) matches
                tagged Valid (tagged Tag_ColWiseAppend .c): if (c.num_cols != 16 || c.tensor_idx == c.vector_idx || c.tensor_idx == c.index_idx || c.vector_idx == c.index_idx) begin $display("FAIL col append config"); $finish(1); end
                default: begin $display("FAIL col append tag"); $finish(1); end
            endcase
            if (isValid(config_0.cu1) || isValid(config_1.mu1) || isValid(config_2.mu1) || isValid(config_3.mu1) || isValid(config_4.mu1)) begin
                $display("FAIL generated slot classification"); $finish(1);
            end
            mu.set_new_config(config_0.mu1, config_0.id);
            cu.set_new_config(config_1.cu1);
        endaction
        delay(50);
        action
            ChannelMessage msg = unpack(cuOutputs[accum.output_idx].first);
            ChannelMessage want = ChannelMessage {id: GlobalPortID {sid: config_1.id, pid: accum.output_idx},
                body: tagged Tag_Data tuple3(tagged Tag_Tile expected, 0, 0)};
            if (msg != want) begin $display("FAIL generated accumulated payload/metadata/ID ", fshow(msg)); $finish(1); end
            cuOutputs[accum.output_idx].deq;
        endaction
        action
            ChannelMessage msg = unpack(cuOutputs[accum.output_idx].first);
            if (msg.body != tagged Tag_EndToken || msg.id != GlobalPortID {sid: config_1.id, pid: accum.output_idx}) begin
                $display("FAIL generated End/ID"); $finish(1);
            end
            cuOutputs[accum.output_idx].deq;
        endaction
        await(mu.all_outputs_end_token_dequeued && cu.all_outputs_end_token_dequeued);
        action
            if (transferred != 17 || cuOutputs[accum.output_idx].notEmpty) begin $display("FAIL generated edge count"); $finish(1); end
            $display("PASS generated PackedConfigs: all migrated CU tags, extraction axes, MU slot, emitted routing; Counter -> AccumRetile payload, metadata, IDs, stalls and End");
            $finish(0);
        endaction
    endseq);
endmodule
