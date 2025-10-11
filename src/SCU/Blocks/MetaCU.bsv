import Types::*;
import Vector::*;
import FIFO::*;
import FIFOF::*;
import Parameters::*;
import Instructions::*;
import Operation::*;
import ALU::*;
import StmtFSM::*;
import GetPut::*;

interface PCU_IFC;
endinterface

typedef union tagged {
    void Tag_Idle;
    InstructionIdx Tag_Requesting_Config;
    InstructionIdx Tag_Waiting_For_Config;
    Tuple2#(InstructionIdx, PCUAndTargetConfig) Tag_Computing;
} PCUState deriving (Bits, Eq, FShow);

module mkEmpty (Empty);
    Vector#(4, FIFOF#(ChannelMessage)) in <- replicateM(mkFIFOF);
    Vector#(4, FIFOF#(ChannelMessage)) out <- replicateM(mkFIFOF);

    function toGets(x) = toGetS(x);
    function toPut(x) = toPut(x);

    let pcu <- mkPCU(map(toGets, in), map(toPut, out));
endmodule 

module mkPCU#(
    Vector#(NUM_INPUTS_PER_PCU, GetS#(ChannelMessage)) inputs,
    Vector#(NUM_OUTPUTS_PER_PCU, Put#(ChannelMessage)) outputs,
    Put#(Instruction_Ptr) i_request,
    GetS#(ChannelMessage) r_response
) (PCU_IFC);
    RepeatStatic_IFC repeat_static <- mkRepeatStatic(inputs, outputs);
    Promote_IFC promote <- mkPromote(inputs, outputs);
    Broadcast_IFC broadcast <- mkBroadcast(inputs, outputs);
    // Enumerate_IFC enumerate <- mkEnumerate(inputs, outputs);
    Flatten_IFC flatten <- mkFlatten(inputs, outputs);
    // Flatmap_IFC flatmap <- mkFlatMap(inputs, outputs);
    // RepeatN_IFC repeat_n <- mkRepeatN(inputs, outputs);
    // RepeatRef_IFC repeat_ref <- mkRepeatRef(inputs, outputs);
    TileReshape_IFC reshape <- mkTiledReshape(inputs, outputs);
    Reassemble_IFC reassemble <- mkReassemble(inputs, outputs);
    Partition_IFC partition <- mkPartition(inputs, outputs);

    Vector#(NUM_INPUTS_PER_PCU, FIFO#(ChannelMessage)) inputs <- replicateM(mkFIFO);
    Vector#(NUM_OUTPUTS_PER_PCU, FIFO#(ChannelMessage)) external_outputs <- replicateM(mkFIFO);

    Reg#(PCUState) state <- mkReg(tagged Tag_Idle);
    Reg#(Vector#(NUM_INPUTS_PER_PCU, Bool)) done_inputs <- mkReg(replicate(False));
    Reg#(Vector#(NUM_OUTPUTS_PER_PCU, Bool)) done_outputs <- mkReg(replicate(False));

    FIFO#(InstructionIdx) instruction_request <- mkFIFO;
    FIFO#(PCUAndTargetConfig) instruction_response <- mkFIFO;

    // Configure the PCU to the next instruction
    for (Integer i = 0; i < fromInteger(valueOf(NUM_INPUTS_PER_PCU)); i = i + 1) begin

        rule configure_first if (inputs[i].first matches tagged Tag_Instruction .instruction_ptr &&& state matches tagged Tag_Idle);
            // $display("Idle to Requesting Config");
            state <= tagged Tag_Requesting_Config instruction_ptr.instruction_idx;
            inputs[i].deq;
        endrule

        rule swallow_configs_while_requesting if (inputs[i].first matches tagged Tag_Instruction .incoming_instruction_ptr &&& state matches tagged Tag_Requesting_Config .instruction_idx &&& incoming_instruction_ptr.instruction_idx == instruction_idx);
            // $display("Swallowing redundant instruction");
            inputs[i].deq;
        endrule

        rule swallow_configs_while_waiting if (inputs[i].first matches tagged Tag_Instruction .incoming_instruction_ptr &&& state matches tagged Tag_Waiting_For_Config .instruction_idx &&& incoming_instruction_ptr.instruction_idx == instruction_idx);    
            // $display("Swallowing redundant instruction");
            inputs[i].deq;
        endrule

        rule swallow_configs_while_computing if (inputs[i].first matches tagged Tag_Instruction .incoming_instruction_ptr &&& state matches tagged Tag_Computing {.instruction_idx, .instruction} &&& incoming_instruction_ptr.instruction_idx == instruction_idx);
            // $display("Swallowing redundant instruction");
            inputs[i].deq;
        endrule
    end

    rule request_config if (state matches tagged Tag_Requesting_Config .instruction_idx);
        // $display("Requesting Config");
        instruction_request.enq(instruction_idx);
        state <= tagged Tag_Waiting_For_Config instruction_idx;
    endrule

    rule program_config if (state matches tagged Tag_Waiting_For_Config .instruction_idx);
        // $display("Waiting for config -> Tag_computing");
        let instruction = instruction_response.first.pcu_config;
        instruction_response.deq;
        state <= tagged Tag_Computing tuple2(instruction_idx, instruction_response.first);

        case (instruction.op) matches
            tagged Tag_RepeatStatic .repeat_static_inst:
                begin
                    repeat_static.allocate(repeat_static_inst);
                end

            tagged Tag_Promote .promote_inst:
                begin
                    promote.allocate(promote_inst);
                end

            tagged Tag_Broadcast .broadcast_inst:
                begin
                    broadcast.allocate(broadcast_inst);
                end

            tagged Tag_Enumerate .enumerate_inst:
                begin
                    enumerate.allocate(enumerate_inst);
                end

            tagged Tag_Flatten .flatten_inst:
                begin
                    flatten.allocate(flatten_inst);
                end

            tagged Tag_FlatMap .flatmap_inst:
                begin
                    flatmap.allocate(flatmap_inst);
                end

            tagged Tag_RepeatN .repeat_n_inst:
                begin
                    repeat_n.allocate(repeat_n_inst);
                end

            tagged Tag_RepeatRef .repeat_ref_inst:
                begin
                    repeat_ref.allocate(repeat_ref_inst);
                end

            tagged Tag_Reshape .reshape_inst:
                begin
                    reshape.allocate(reshape_inst);
                end

            tagged Tag_Reassemble .reassemble_inst:
                begin
                    reassemble.allocate(reassemble_inst);
                end

            tagged Tag_Rotate .rotate_inst:
                begin
                    rotate.allocate(rotate_inst);
                end

            tagged Tag_Parallelize .parallelize_inst:
                begin
                    parallelize.allocate(parallelize_inst);
                end

            tagged Tag_Partition .partition_inst:
                begin
                    partition.allocate(partition_inst);
                end
        endcase

        let port_mappings = instruction_response.first.target.port_mappings;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_INPUTS_PER_PCU)); i = i + 1) begin
            if (port_mappings[i] matches tagged Valid .port_mapping) begin
                $display("Enqueuing instruction %s to output %d", fshow(port_mapping), i);
                external_outputs[i].enq(tagged Tag_Instruction port_mapping);
            end
        end
    endrule

    // Transition: Configuring -> Idle
    rule config_to_idle if (state matches tagged Tag_Computing {.instruction_idx, .instruction} &&& map(isValid, instruction.pcu_config.input_ports) == done_inputs &&& map(isValid, instruction.pcu_config.output_ports) == done_outputs);
        // $display("Configuring to Idle because selected inputs is %s and done inputs is %s and selected outputs is %s and done outputs is %s", fshow(map(isValid, instruction.input_ports)), fshow(done_inputs), fshow(map(isValid, instruction.output_ports)), fshow(done_outputs));
        
        // For each output, if done_outputs[i] is True, enqueue an end token
        for (Integer i = 0; i < fromInteger(valueOf(NUM_OUTPUTS_PER_PCU)); i = i + 1) begin
            if (done_outputs[i]) begin
                external_outputs[i].enq(tagged Tag_EndToken);
            end
        end

        state <= tagged Tag_Idle;
        done_inputs <= replicate(False);
        done_outputs <= replicate(False);
    endrule

    for (Integer j = 0; j < fromInteger(valueOf(NUM_OUTPUTS_PER_PCU)); j = j + 1) begin
        rule drain_output if (state matches tagged Tag_Computing {.instruction_idx, .instruction} &&& instruction.pcu_config.output_ports[j] matches tagged Valid .out_idx);
            let out = outputs[j].first;
            outputs[j].deq;
            external_outputs[out_idx].enq(out);

            if (out matches tagged Tag_EndToken) begin
                done_outputs[j] <= True;
                // $display("Setting done_outputs[%d] to True", j);
            end
        endrule
    end

    method ActionValue#(InstructionIdx) get_instruction_request();
        instruction_request.deq;
        return instruction_request.first;
    endmethod

    method Action done();
        // todo.
    endmethod
endmodule