"""Generate only transport wrappers; operator behavior comes from production BSV."""
# (module import, constructor, input interfaces, output interfaces, config type)
META = 'ReconfigurableMetaUnitConfig'
COMPUTE = 'ReconfigurableComputeUnitConfig'
SPECS = {}
# The production branch implements these operations with one metadata core.
for name in ('Flatten', 'Promote', 'RepeatStatic', 'FilterLastTile', 'TakeLast', 'TiledReshape', 'Reshape', 'Broadcast', 'StepParallelize', 'Parallelize', 'RepeatRef', 'ExpandRef', 'Printer', 'Partition', 'Reassemble', 'EagerMerge', 'Select', 'Filter', 'Rotate', 'PromoteOuter', 'ParallelHelper', 'ParallelSync', 'Deparallelize', 'StepDeparallelize', 'Counter'):
    SPECS[name] = ('UnifiedMeta', 'mkUnifiedMeta(0)',
                   [f'recv[{i}]' for i in range(4)], [f'send[{i}]' for i in range(4)], META)
SPECS['UnaryMap'] = ('UnaryMap', 'mkUnaryMap(alu.compute_unary, 0)', ['recv'], ['send'], COMPUTE)
SPECS['BinaryMap'] = ('BinaryMap', 'mkBinaryMap(alu.compute_binary, 0)', ['recv[0]', 'recv[1]'], ['send'], COMPUTE)
SPECS['Matmul'] = ('BinaryMap', 'mkBinaryMap(alu.compute_binary, 0)', ['recv[0]', 'recv[1]'], ['send'], COMPUTE)
SPECS['Accum'] = ('Accum', 'mkAccum(alu.compute_binary, 0)', ['recv'], ['send'], COMPUTE)
SPECS['AccumRetile'] = SPECS['Accum']
SPECS['AddressStream'] = ('ReconfigurableIOUnit', 'mkFileAddressStream', ['recv_control0', 'recv_control1', 'recv_data'], ['send_data'], 'ReconfigurableIOUnitConfig')
SPECS['Literal'] = ('ReconfigurableIOUnit', 'mkAR_Const(0)', [], ['send_data'], 'ReconfigurableIOUnitConfig')
SPECS['IOPrefetch'] = ('BSV_PMU', '', [], [], 'Bit#(1)')
SPECS['Bufferize'] = ('ReconfigurableMemoryUnit', '', [], [], 'ReconfigurableMemoryUnitConfig')

for name in ('RowWiseAppend','ColWiseAppend'):
    SPECS[name] = (name,f'mk{name}(0)',['recv_tensor','recv_vector','recv_index'],['send'],COMPUTE)
SPECS['RetileStreamify'] = ('TiledRetileStreamify','mkTiledRetileStreamify(0)',['recv'],['send'],COMPUTE)
SPECS['AccumLogicalTile'] = ('AccumLogicalTile','mkAccumLogicalTile(alu.compute_binary, 0)',
                        ['recv_from_ext','recv_from_pmu'],['send_to_ext','send_to_pmu'],COMPUTE)


def source(kind):
    if kind == 'IOPrefetch':
        from prefetch_wrapper import source as prefetch_source
        return prefetch_source()
    if kind not in SPECS:
        raise ValueError(f'Unsupported hardware operator: {kind}; no software fallback')
    package, constructor, inputs, outputs, cfg_type = SPECS[kind]
    unified = cfg_type == META
    if unified:
        package, constructor = 'UnifiedMeta', 'mkUnifiedMeta(0)'
        inputs, outputs = [f'recv[{i}]' for i in range(4)], [f'send[{i}]' for i in range(4)]
    imports = [package]
    setup = ''
    done = 'op.all_outputs_end_token_dequeued'
    configure = 'op.set_new_config(cfg);'
    if kind in ('UnaryMap', 'BinaryMap', 'Accum', 'AccumRetile', 'AccumLogicalTile'):
        imports += ['ALU']; setup = 'ALU alu <- mkALU;'
    if kind == 'Matmul':
        imports += ['ALU', 'ReconfigurableMatmulUnit']; setup = 'ALU alu <- mkMatmulALU;'
    if unified:
        setup += """Vector#(4, Reg#(Maybe#(UInt#(2)))) input_select <- replicateM(mkReg(tagged Invalid));
 Vector#(4, Reg#(Maybe#(UInt#(2)))) output_select <- replicateM(mkReg(tagged Invalid));"""
        configure = """op.set_new_config(cfg, unpack(0));
   if (cfg matches tagged Valid .v) begin
     match {.is, .os} = decodeMetaUnitIndices(v);
     for (Integer i=0; i<4; i=i+1) begin input_select[i] <= is[i]; output_select[i] <= os[i]; end
   end"""
    if kind == 'AddressStream':
        imports += ['AddressStream', 'AddressStreamFile', 'GetPut']
        setup = """
 let op <- mkAddressStream;
 Reg#(Bool) read_mode <- mkReg(False);
 PulseWire read_taken <- mkPulseWire;
 Get#(AddressRequest) gated_request = interface Get;
   method ActionValue#(AddressRequest) get if (!read_mode || cmd[24] == 0 || cmd[25] == 1);
     let req <- op.request.get;
     if (!req.write) read_taken.send;
     return req;
   endmethod
 endinterface;
 let memory <- mkAddressStreamFile(gated_request, op.response);
 """
        configure = 'let ac = normalizeAddressStreamCfg(fromMaybe(?, cfg)); op.set_config(ac, unpack(0)); memory.configure(ac); read_mode <= isValid(ac) && addressStreamReads(fromMaybe(?,ac));'
        done = '(op.done && memory.idle)'
    if kind == 'Literal': configure = 'op.set_new_config(cfg, unpack(0));'
    if kind == 'Bufferize':
        setup = '''Vector#(4, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
 Vector#(4, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
 Reg#(Maybe#(GlobalPortID)) identity <- mkReg(tagged Valid unpack(0));
 let op <- mkMemoryUnit(ins, outs, identity, 0, 0, 0, replicate(False));
 rule credits;
   op.offchip_read_credit_grant(cmd[24] == 0 || cmd[25] == 1); op.offchip_write_credit_grant(True);
 endrule
 rule no_neighbors;
   if (op.has_remote_output) $fatal(1, "Standalone PMU emitted remote traffic");
 endrule'''
        done = '(op.all_outputs_end_token_dequeued && !op.configuration_pending'
        done += ''.join(f' && !ins[{i}].notEmpty && !outs[{i}].notEmpty' for i in range(4)) + ')'
    elif kind != 'AddressStream':
        setup += f'\n let op <- {constructor};'
    lines = ['import Vector::*; import FIFOF::*; import Types::*; import Parameters::*; import Configs::*; import CommitIfc::*;']
    lines += [f'import {p}::*;' for p in imports]
    lines += ['''import "BDPI" function ActionValue#(Bit#(64)) operator_begin(Bit#(32) bits, Bit#(32) cfg_bits);
import "BDPI" function ActionValue#(Bit#(16384)) operator_config();
import "BDPI" function ActionValue#(Bit#(2048)) operator_input(Bit#(32) lane);
import "BDPI" function Action operator_output(Bit#(32) lane, Bit#(2048) data);
import "BDPI" function Action operator_end(Bit#(64) cycle, Bit#(32) accepted, Bit#(32) status);
(* synthesize *)
module mkOperator(Empty);
 Reg#(Bit#(64)) cycle <- mkReg(0);
 Reg#(Bool) configured <- mkReg(False);
 RWire#(Bit#(64)) command <- mkRWire;
 PulseWire applied <- mkPulseWire;
 RWire#(Bool) done_snapshot <- mkRWire;
 RWire#(Bool) request_snapshot <- mkRWire;
 Vector#(4, PulseWire) sent <- replicateM(mkPulseWire);
 Vector#(4, PulseWire) accepted <- replicateM(mkPulseWire);
 Bit#(64) cmd = fromMaybe(0, command.wget);
''', setup,
        f''' if (valueOf(SizeOf#(ChannelMessageBits)) > 2048 || valueOf(SizeOf#(Maybe#({cfg_type}))) > 16384)
   error("Operator protocol envelope too small");
 rule begin_cycle;
   let c <- operator_begin(fromInteger(valueOf(SizeOf#(ChannelMessageBits))), fromInteger(valueOf(SizeOf#(Maybe#({cfg_type})))));
   command.wset(c);
 endrule
 rule configure (isValid(command.wget) && cmd[7:0] == 1 && !configured);
   let bits <- operator_config;
   Maybe#({cfg_type}) cfg = unpack(truncate(bits));
   {configure}
   configured <= True;
   applied.send;
 endrule''']
    if kind == 'Bufferize':
        for i in range(4):
            lines += [f'''rule input_{i} (isValid(command.wget) && cmd[7:0] == 0 && configured && cmd[{8+i}] == 1);
 let bits <- operator_input({i}); ins[{i}].enq(truncate(bits)); accepted[{i}].send;
 endrule
 rule output_{i} (isValid(command.wget) && cmd[7:0] == 0 && configured && cmd[{16+i}] == 1);
 operator_output({i}, zeroExtend(outs[{i}].first)); outs[{i}].deq; sent[{i}].send;
 endrule''']
    elif unified:
        for i in range(4):
            accepts = ' || '.join(f'(input_select[{j}] == tagged Valid {i} && op.recv[{j}].accept)' for j in range(4))
            lines += [f'''rule input_{i} (isValid(command.wget) && cmd[7:0] == 0 && configured && cmd[{8+i}] == 1);
 let bits <- operator_input({i});
 for (Integer j=0; j<4; j=j+1) if (input_select[j] == tagged Valid {i}) op.recv[j].datain(truncate(bits));
 endrule
 rule accept_{i} (isValid(command.wget) && cmd[7:0] == 0 && configured && cmd[{8+i}] == 1 && ({accepts}));
 accepted[{i}].send;
 endrule
 rule output_{i} (isValid(command.wget) && cmd[7:0] == 0 && configured &&& output_select[{i}] matches tagged Valid .physical &&& cmd[UInt#(6)'(16+zeroExtend(physical))] == 1 &&& op.send[{i}].dataout matches tagged Valid .bits);
 op.send[{i}].ack; operator_output(zeroExtend(pack(physical)), zeroExtend(bits)); sent[{i}].send;
 endrule''']
    else:
        for i, port in enumerate(inputs):
            lines += [f'''rule input_{i} (isValid(command.wget) && cmd[7:0] == 0 && configured && cmd[{8+i}] == 1);
 let bits <- operator_input({i}); op.{port}.datain(truncate(bits));
 endrule
 rule accept_{i} (isValid(command.wget) && cmd[7:0] == 0 && configured && cmd[{8+i}] == 1 && op.{port}.accept);
 accepted[{i}].send;
 endrule''']
        for i, port in enumerate(outputs):
            lines += [f'''rule output_{i} (isValid(command.wget) && cmd[7:0] == 0 && configured && cmd[{16+i}] == 1 &&& op.{port}.dataout matches tagged Valid .bits);
 op.{port}.ack; operator_output({i}, zeroExtend(bits)); sent[{i}].send;
 endrule''']
    request_status = ''
    if kind == 'AddressStream':
        lines += ['rule snapshot_request; request_snapshot.wset(read_mode && op.request_ready && memory.request_ready); endrule']
        request_status = 'status[6] = pack(fromMaybe(False, request_snapshot.wget)); status[7] = pack(read_taken);'
    if kind == 'Bufferize':
        lines += ['rule snapshot_request; request_snapshot.wset(op.offchip_read_credit_wanted); endrule']
        request_status = 'status[6] = pack(fromMaybe(False, request_snapshot.wget));'
    shutdown = ''
    if kind == 'Bufferize':
        lines += ['rule print_stats (isValid(command.wget) && cmd[7:0] == 2); op.print_stats; endrule']
    lines += [f'''rule snapshot_status;
 done_snapshot.wset({done});
 endrule
 (* fire_when_enabled, no_implicit_conditions *)
 rule end_cycle (isValid(command.wget));
 Bit#(32) mask = 0;
 for (Integer i=0; i<4; i=i+1) mask[i] = pack(accepted[i]);
 Bit#(32) status = 0;
 status[0] = pack(applied);
 status[1] = pack(fromMaybe(False, done_snapshot.wget));
 for (Integer i=0; i<4; i=i+1) status[2+i] = pack(sent[i]);
 {request_status}
 operator_end(cycle, mask, status);
 cycle <= cycle + 1;
 if (cmd[7:0] == 2) begin {shutdown} $finish(0); end
 endrule
endmodule
''']
    if kind in ('RowWiseAppend', 'ColWiseAppend'):
        # Keep the standalone transport top as the synthesis boundary. These
        # modules have configuration/streaming schedules that require inlining
        # when there is no reconfigurable scalar-unit wrapper around them.
        from pathlib import Path
        implementation = Path(__file__).resolve().parents[2] / 'src/SCU/Operators' / f'{kind}.bsv'
        body = implementation.read_text().replace('(* synthesize *)', '')
        lines = [line for line in lines if line != f'import {kind}::*;']
        lines.insert(0, body)
        lines = [line.replace(' rule configure (',
            ' (* preempts = "configure, op_compute_data", preempts = "configure, op_handle_end_token" *)\n rule configure (') for line in lines]
    return '\n'.join(lines)
