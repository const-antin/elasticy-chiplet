import Vector::*;
import Parameters::*;
import Configs::*;
import MetaInstructions::*;
import MetaDecode::*;

function Vector#(NUM_PORTS, Maybe#(PortID)) validationPorts(Bit#(NUM_PORTS) mask);
    Vector#(NUM_PORTS, Maybe#(PortID)) ports = replicate(tagged Invalid);
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
        if (mask[i] == 1) ports[i] = tagged Valid fromInteger(valueOf(NUM_PORTS) - 1 - i);
    return ports;
endfunction

// Pure validation: all legacy tags lower to supported masks. Physical ports
// are deliberately reversed to distinguish physical routing from logical slots.
module mkMetaInstructionValidationTest(Empty);
    rule check;
        Vector#(2, PortID) pair_ports = replicate(3); pair_ports[1] = 2;
        Vector#(2, Maybe#(PortID)) selectors = replicate(tagged Invalid);
        selectors[1] = tagged Valid 0;
        Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(PortID)) buckets = replicate(tagged Invalid);
        buckets[0] = tagged Valid 2; buckets[1] = tagged Valid 1;
        SelectConfig scan = SelectConfig {trigger_input_idx: 3, feedback_input_idx: 2, ctr_max_input_idx: 1,
            output_idx: 3, index_output_idx: tagged Invalid, init_data: 0, init_st: 0, init_t_st: 0, num_contexts: 1};
        Vector#(29, ReconfigurableMetaUnitConfig) configs = replicate(tagged Tag_Printer PrinterConfig {input_idx: 3});
        configs[0] = tagged Tag_Broadcast BroadcastConfig {input_idx: 3, output_idx: validationPorts(10)};
        configs[1] = tagged Tag_ExpandRef ExpandRefConfig {input_data: 3, input_ref: 2, output_idx: 1, rank: 1};
        configs[2] = tagged Tag_Flatten FlattenConfig {input_idx: 3, output_idx: 1, rank: 1};
        configs[3] = tagged Tag_Partition PartitionConfig {input_idx: 2, sel_idx: 3, output_idx: validationPorts(10), min_sel_idx: 0, hold_rank: 1};
        configs[4] = tagged Tag_Promote PromoteConfig {input_idx: 3, output_idx: 1, rank: 1};
        configs[5] = tagged Tag_PromoteOuter PromoteOuterConfig {input_idx: pair_ports, output_idx: 1};
        configs[6] = tagged Tag_Reassemble ReassembleConfig {input_idx: buckets, output_idx: 0, num_inputs: 2, sel_fifo_idx: 3, idx_lo: 0, idx_hi: 3, partition_indices: replicate(2), hold_rank: 1};
        configs[7] = tagged Tag_RepeatStatic RepeatStaticConfig {input_idx: 3, output_idx: 1, num_repeats: 2};
        configs[8] = tagged Tag_RepeatRef RepeatRefConfig {input_data: 3, input_ref: 2, output_idx: 1, rank: 1};
        configs[9] = tagged Tag_Reshape ReshapeConfig {input_idx: 3, output_idx: 1, pad_stream: 0, split_dim: 0, chunk_size: 2, pad_value: tagged Valid 0};
        configs[10] = tagged Tag_Rotate RotateConfig {input_idx: 3, output_idx: pair_ports};
        configs[11] = tagged Tag_TiledReshape TiledReshapeConfig {input_idx: 3, output_idx: 1, chunk_size: 2, num_cols: 2, num_rows: 2, pad_value: tagged Valid 0};
        configs[12] = tagged Tag_Counter CounterConfig {input_idx: tagged Invalid, output_idx: 1, max: 4};
        configs[13] = tagged Tag_Counter CounterConfig {input_idx: tagged Valid 3, output_idx: 1, max: 4};
        configs[14] = tagged Tag_FlatMapCounter FlatMapCounterConfig {input_idx: 3, output_idx: 1};
        configs[15] = tagged Tag_Printer PrinterConfig {input_idx: 3};
        configs[16] = tagged Tag_ParallelHelper ParallelHelperConfig {input_idx: 3, output_idx: pair_ports};
        configs[17] = tagged Tag_ParallelSync ParallelSyncConfig {input_idx: pair_ports, output_idx: pair_ports};
        configs[18] = tagged Tag_Parallelize ParallelizeConfig {input_idx: 3, output_idx: validationPorts(3), par_factor: 2, grid_rows: 2, grid_cols: 2};
        configs[19] = tagged Tag_Deparallelize DeparallelizeConfig {input_idx: validationPorts(3), output_idx: 1};
        configs[20] = tagged Tag_EagerMerge EagerMerge2 {data_inputs: pair_ports, selector_inputs: selectors, output_idx: 3, selector_output_idx: 2, merge_rank: 1, input_offsets: replicate(0)};
        configs[21] = tagged Tag_FilterLastTile FilterLastTileConfig {input_idx: 3, output_idx: 1};
        configs[22] = tagged Tag_StepParallelize StepParallelizeConfig {input_idx: 3, output_idx: validationPorts(3), par_factor: 2, rank: 1, switch_cycles: replicate(1)};
        configs[23] = tagged Tag_StepDeparallelize StepDeparallelizeConfig {input_idx: validationPorts(3), output_idx: 1, par_factor: 2, rank: 1, switch_cycles: replicate(1)};
        configs[24] = tagged Tag_Select scan;
        scan.index_output_idx = tagged Valid 2;
        configs[25] = tagged Tag_Select scan;
        configs[26] = tagged Tag_Filter FilterConfig {data_input_idx: 3, ctr_input_idx: 2, output_idx: 1, inclusive: True, tc: 4};
        configs[27] = tagged Tag_TakeLast TakeLastConfig {input_idx: 3, output_idx: 1, rank: 1};
        MetaInstruction native = defaultMetaInstruction;
        native.flow = MetaCount; native.route = MetaMulticast; native.outputs = validationPorts(10);
        configs[28] = tagged Tag_MetaInstruction native;
        for (Integer i = 0; i < 29; i = i + 1) begin
            let lowered = decodeMetaInstruction(configs[i]);
            if (!validMetaInstruction(lowered)) begin $display("FAIL legacy validation config %0d", i); $finish(1); end
        end
        // Every single-result sequencer must reject an output-only hole.
        Vector#(7, MetaFlow) single_flows = replicate(MetaCount);
        single_flows[1] = MetaRepeat; single_flows[2] = MetaReference;
        single_flows[3] = MetaChunk; single_flows[4] = MetaGridChunk;
        single_flows[5] = MetaGather; single_flows[6] = MetaMarkers;
        for (Integer i = 0; i < 7; i = i + 1) begin
            MetaInstruction c = defaultMetaInstruction;
            c.flow = single_flows[i]; c.parameters[2] = 2;
            c.inputs = validationPorts(i == 0 ? 0 : (i == 2 ? 3 : (i == 5 ? 7 : 1)));
            c.outputs = validationPorts(1);
            if (!validMetaInstruction(c)) begin $display("FAIL sequencer %0d base", i); $finish(1); end
            c.outputs = validationPorts(2);
            if (validMetaInstruction(c)) begin $display("FAIL accepted sequencer %0d output hole", i); $finish(1); end
            c.route = MetaMulticast;
            if (!validMetaInstruction(c)) begin $display("FAIL rejected sequencer %0d sparse multicast", i); $finish(1); end
            c.inputs = validationPorts(8);
            if (validMetaInstruction(c)) begin $display("FAIL accepted sequencer %0d input hole", i); $finish(1); end
        end
        // Exhaust all masks for paired transport and rotating lane prefixes.
        for (Integer im = 0; im < 16; im = im + 1)
            for (Integer om = 0; om < 16; om = om + 1) begin
                MetaInstruction c = defaultMetaInstruction;
                c.inputs = validationPorts(fromInteger(im)); c.outputs = validationPorts(fromInteger(om));
                c.route = MetaPair;
                if (validMetaInstruction(c) != (im == 3 && om == 3)) begin $display("FAIL pair masks %0d %0d", im, om); $finish(1); end
                c.route = MetaStepInput; c.parameters[0] = 2;
                if (validMetaInstruction(c) != (im == 3 && om == 1)) begin $display("FAIL step input masks %0d %0d", im, om); $finish(1); end
                c.route = MetaGridScatter;
                if (validMetaInstruction(c) != (im == 1 && om == 3)) begin $display("FAIL grid masks %0d %0d", im, om); $finish(1); end
                c.route = MetaSingle; c.predicate = MetaIndexFilter;
                if (validMetaInstruction(c) != (im == 3 && (om == 0 || om == 1))) begin $display("FAIL index filter masks %0d %0d", im, om); $finish(1); end
            end
        MetaInstruction c = decodeMetaInstruction(configs[20]);
        c.inputs = validationPorts(3);
        if (validMetaInstruction(c)) begin $display("FAIL missing merge selector"); $finish(1); end
        c = decodeMetaInstruction(configs[24]); c.inputs = validationPorts(3);
        if (validMetaInstruction(c)) begin $display("FAIL missing contexts trip count"); $finish(1); end
        c = decodeMetaInstruction(configs[19]); c.parameters[0] = 0;
        if (validMetaInstruction(c)) begin $display("FAIL zero rotating lanes"); $finish(1); end
        c.parameters[0] = fromInteger(valueOf(NUM_PORTS) + 1);
        if (validMetaInstruction(c)) begin $display("FAIL overflowing rotating lanes"); $finish(1); end
        c = decodeMetaInstruction(configs[17]); c.outputs[1] = c.outputs[0];
        if (validMetaInstruction(c)) begin $display("FAIL duplicate physical outputs"); $finish(1); end
        $display("PASS native MU logical mask validation: all legacy tags, sequencer holes, exhaustive pair/grid/step/filter masks"); $finish(0);
    endrule
endmodule
