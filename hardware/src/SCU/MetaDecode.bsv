import Parameters::*;
import Vector::*;
import Configs::*;
import MetaInstructions::*;

// Configuration-time lowering only. Operator names do not enter the payload
// path or streaming state. Orthogonal fields can also be programmed directly.
function MetaInstruction decodeMetaInstruction(ReconfigurableMetaUnitConfig cfg);
    MetaInstruction c = defaultMetaInstruction;
    match {.ins, .outs} = decodeMetaUnitIndices(cfg);
    c.inputs = ins; c.outputs = outs;
    case (cfg) matches
        tagged Tag_MetaInstruction .x: c = x;
        tagged Tag_Broadcast .x: c.route = MetaMulticast;
        tagged Tag_Flatten .x: begin c.stop_op = MetaFlatten; c.rank = x.rank; end
        tagged Tag_Promote .x: begin c.stop_op = MetaPromote; c.rank = x.rank; end
        tagged Tag_TakeLast .x: begin c.predicate = MetaLogicalLast; c.rank = x.rank; end
        tagged Tag_Filter .x: begin
            c.predicate = MetaIndexFilter; c.inclusive = x.inclusive;
            c.parameters[0] = extend(x.tc);
        end
        tagged Tag_Rotate .x: c.route = MetaAlternateOutput;
        tagged Tag_PromoteOuter .x: c.route = MetaAlternateInput;
        tagged Tag_ParallelSync .x: c.route = MetaPair;
        tagged Tag_ParallelHelper .x: c.route = MetaAlternateOutput;
        tagged Tag_Partition .x: begin
            c.route = MetaPartition; c.stop_op = MetaClamp; c.rank = x.hold_rank;
            c.parameters[0] = extend(x.min_sel_idx);
        end
        tagged Tag_Parallelize .x: begin
            c.route = MetaGridScatter;
            c.parameters[0] = extend(x.par_factor);
            c.parameters[1] = extend(x.grid_rows); c.parameters[2] = extend(x.grid_cols);
        end
        tagged Tag_Deparallelize .x: begin
            c.route = MetaRoundRobinInput;
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                if (isValid(x.input_idx[i])) c.parameters[0] = c.parameters[0] + 1;
        end
        tagged Tag_StepParallelize .x: begin
            c.route = MetaStepScatter; c.rank = x.rank;
            c.parameters[0] = extend(x.par_factor);
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                c.parameters[i+1] = extend(x.switch_cycles[i]);
        end
        tagged Tag_StepDeparallelize .x: begin
            c.route = MetaStepInput; c.rank = x.rank; c.stop_op = MetaClamp;
            c.parameters[0] = extend(x.par_factor);
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                c.parameters[i+1] = extend(x.switch_cycles[i]);
        end
        tagged Tag_Counter .x: begin
            c.flow = MetaCount; c.triggered = isValid(x.input_idx);
            c.inputs[0] = x.input_idx; c.parameters[0] = extend(x.max);
        end
        tagged Tag_FlatMapCounter .x: begin
            c.flow = MetaCount; c.triggered = True; c.dynamic_count = True;
        end
        tagged Tag_FilterLastTile .x: c.flow = MetaMarkers;
        tagged Tag_RepeatStatic .x: begin c.flow = MetaRepeat; c.parameters[0] = extend(x.num_repeats); end
        tagged Tag_ExpandRef .x: begin c.flow = MetaReference; c.rank = x.rank; end
        tagged Tag_RepeatRef .x: begin c.flow = MetaReference; c.rank = x.rank; c.reference_skip = True; end
        tagged Tag_Reshape .x: begin
            c.flow = MetaChunk; c.parameters[0] = extend(x.chunk_size);
            c.parameters[1] = extend(x.split_dim);
            c.pad_enabled = isValid(x.pad_value); c.fill = fromMaybe(0, x.pad_value);
        end
        tagged Tag_TiledReshape .x: begin
            c.flow = MetaGridChunk; c.parameters[0] = extend(x.chunk_size);
            c.parameters[1] = extend(x.num_cols); c.parameters[2] = extend(x.num_rows);
            c.pad_enabled = isValid(x.pad_value); c.fill = fromMaybe(0, x.pad_value);
        end
        tagged Tag_Reassemble .x: begin
            c.flow = MetaGather; c.rank = x.hold_rank;
            c.parameters[0] = extend(x.idx_lo); c.parameters[1] = extend(x.idx_hi);
            c.parameters[2] = extend(x.num_inputs);
            for (Integer i = 0; i < valueOf(MAX_FANIN); i = i + 1)
                c.parameters[i+3] = extend(x.partition_indices[i]);
        end
        tagged Tag_EagerMerge .x: begin
            c.flow = MetaMerge; c.rank = x.merge_rank;
            c.parameters[0] = extend(x.input_offsets[0]);
            c.parameters[1] = extend(x.input_offsets[1]);
            c.parameters[2] = unpack(zeroExtend(pack(map(isValid, x.selector_inputs))));
        end
        tagged Tag_Select .x: begin
            c.flow = MetaContexts; c.parameters[0] = x.num_contexts == 0 ? 1 : extend(x.num_contexts);
            c.parameters[1] = x.autonomous ? 1 : 0;
            c.parameters[2] = x.invocation_count;
            c.parameters[3] = zeroExtend(x.trip_count);
            c.parameters[4] = x.emit_final ? 1 : 0;
            c.parameters[5] = zeroExtend(x.ragged_tile_fold);
            c.fill = x.init_data; c.initial_st = x.init_st; c.initial_tst = x.init_t_st;
        end
        tagged Tag_Printer .x: begin end
    endcase
    return c;
endfunction
