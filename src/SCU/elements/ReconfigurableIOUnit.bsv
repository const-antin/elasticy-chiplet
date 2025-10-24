import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import InputAdapter::*;
import StmtFSM::*;
import PreemptionTable::*;
import Operation::*;
import ConfigReg::*;

/// PCU Configuration
typedef 4 NUM_INPUTS_PER_PCU;
typedef 4 NUM_OUTPUTS_PER_PCU;
typedef 4 NUM_INPUTS;
typedef 4 NUM_OUTPUTS;

typedef 4 DYN_OFF_CHIP_LOAD_NUM_OUTPUTS;
typedef 4 DYN_OFF_CHIP_LOAD_NUM_INPUTS;
typedef 4 ADDRESS_READER_NUM_OUTPUTS;
typedef 4 ADDRESS_READER_NUM_INPUTS;
typedef 4 ADDRESS_WRITER_NUM_OUTPUTS;
typedef 4 ADDRESS_WRITER_NUM_INPUTS;
typedef 4 SELECT_GEN_NUM_OUTPUTS;
typedef 4 SELECT_GEN_NUM_INPUTS;

typedef 4 MAX_FANIN;

// ------------ utils ------------
function Action print_debug(UInt#(64) cycle_count, String module_name, SubUnitID id);
  return action
    if (valueOf(PRINT_DEBUG_OPERATION) == 1)
      $display("[Cycle %0d, id:%0d] %s active", cycle_count, id, module_name);
  endaction;
endfunction

function Bit#(m) resize(Bit#(n) x);
  Bit#(TMax#(m,n)) x_ext = zeroExtend(x);
  Bit#(m) y = truncate(x_ext);
  return y;
endfunction

function Action enq(FIFOF#(ChannelMessage) x, ChannelMessageBody d, String m, SubUnitID id, UInt#(64) cc, UInt#(32) port_, GlobalPortID target);
  return action
    if (valueOf(PRINT_ENQUEUE) == 1) begin
      if (d matches tagged Tag_Data .current)
        $display("[Cycle %0d, ID %0d] %s enq port %0d, Data: %0s", cc, id, m, port_, fshow(current));
      else
        $display("[Cycle %0d, ID %0d] %s enq port %0d, %0s", cc, id, m, port_, fshow(d));
    end
    x.enq(ChannelMessage{ body: d, id: target });
  endaction;
endfunction

// ================== IO Configs ==================
typedef struct {
  Int#(32)  input_idx;
  Int#(32)  output_idx;
  SubUnitID  id;
  UInt#(32) rank;
  PortID target_pid;
} AddressReaderConfig deriving (Bits, FShow);

typedef struct {
  Int#(32)  input_idx;
  Int#(32)  output_idx;
  SubUnitID  id;
  PortID target_pid;
} AddressWriterConfig deriving (Bits, FShow);

typedef struct {
  Int#(32)  input_idx;
  Int#(32)  output_idx;
  SubUnitID  id;
  PortID target_pid;
} DynOffChipLoadConfig deriving (Bits, FShow);

typedef struct {
  Int#(32)  input_idx;
  Int#(32)  output_idx;
  SubUnitID  id;
  UInt#(32) rank;
  PortID target_pid;
} SelectGenConfig deriving (Bits, FShow);


typedef union tagged {
  AddressReaderConfig   Tag_AddressReader;
  AddressWriterConfig   Tag_AddressWriter;
  DynOffChipLoadConfig  Tag_DynOffChipLoad;
  SelectGenConfig       Tag_SelectGen;
} ReconfigurableIOUnitConfig deriving (Bits, FShow);

function SubUnitID getSubUnitID(ReconfigurableIOUnitConfig cfg);
  SubUnitID id;
  case (cfg) matches
    tagged Tag_AddressReader   .c: id = c.id;
    tagged Tag_AddressWriter   .c: id = c.id;
    tagged Tag_DynOffChipLoad  .c: id = c.id;
    tagged Tag_SelectGen       .c: id = c.id;
  endcase
  return id;
endfunction

// ================== IO State ==================
typedef struct {
  Tile acc;
  UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1)) col_ptr;
} AddressReaderState deriving (Bits, FShow);

typedef struct {} AddressWriterState   deriving (Bits, FShow);
typedef struct {} DynOffChipLoadState  deriving (Bits, FShow);
typedef struct {} SelectGenState       deriving (Bits, FShow);

typedef union tagged {
  AddressReaderState   Tag_AddressReader;
  AddressWriterState   Tag_AddressWriter;
  DynOffChipLoadState  Tag_DynOffChipLoad;
  SelectGenState       Tag_SelectGen;
} ReconfigurableIOUnitState deriving (Bits, FShow);

// snapshot
typedef Tuple2#(Maybe#(ReconfigurableIOUnitConfig), Maybe#(ReconfigurableIOUnitState))
  ReconfigurableIOUnitSnapshot;

// ================== AddressReader ==================
interface AddressReader_IFC;
  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot s);
  method Bool active();
endinterface

module mkAddressReader#(
  Vector#(ADDRESS_READER_NUM_INPUTS,  FIFOF#(ChannelMessage))  input_fifos,
  Vector#(ADDRESS_READER_NUM_OUTPUTS, FIFOF#(ChannelMessage))   output_fifos
) (AddressReader_IFC);

  Reg#(Bool)       allocated   <- mkReg(False);
  Reg#(SubUnitID)   id          <- mkRegU;
  Reg#(UInt#(32))  rank        <- mkReg(0);
  Reg#(Int#(32))   input_idx   <- mkReg(0);
  Reg#(Int#(32))   output_idx  <- mkReg(0);
  Reg#(PortID)  target_pid  <- mkReg(0);

  FIFOF#(ChannelMessage) input_fifo  = input_fifos[input_idx];
  FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

  Reg#(Tile)    acc     <- mkReg(0);
  Reg#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) col_ptr <- mkReg(0);
  Reg#(UInt#(64)) cc    <- mkReg(0);

  Wire#(Bool) activityWire <- mkDWire(False);

  Reg#(StreamID) incorrect_sid <- mkReg(InstructionIdx { id: 0, compute_type: ComputeType_IO });

  rule incr_cycle; cc <= cc + 1; endrule

  rule forward_data if (allocated &&& input_fifo.first.body matches tagged Tag_Data .current);
    print_debug(cc, "mkAddressReader", id);
    input_fifo.deq;
    enq(output_fifo, tagged Tag_Data current, "mkAddressReader", id, cc, 0,
        GlobalPortID{sid: incorrect_sid, pid: target_pid});
    // example placeholder: update state if you want
    // col_ptr <= col_ptr + 1;
    activityWire <= True;
  endrule

  rule forward_end if (allocated &&& input_fifo.first.body matches tagged Tag_EndToken);
    print_debug(cc, "mkAddressReader", id);
    input_fifo.deq;
    enq(output_fifo, tagged Tag_EndToken, "mkAddressReader", id, cc, 0,
        GlobalPortID{sid: incorrect_sid, pid: target_pid});
  endrule

  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
    if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AddressReader .x) begin
      allocated  <= True;
      id         <= x.id;
      input_idx  <= x.input_idx;
      output_idx <= x.output_idx;
      rank       <= x.rank;
      target_pid <= x.target_pid;

      if (tpl_2(snapshot) matches tagged Valid .sv &&& sv matches tagged Tag_AddressReader .s) begin
        acc     <= s.acc;
        col_ptr <= s.col_ptr;
      end else begin
        acc     <= 0;
        col_ptr <= 0;
      end
    end else begin
      allocated <= False;
    end

    Maybe#(ReconfigurableIOUnitState) st = tagged Invalid;
    if (allocated)
      st = tagged Valid tagged Tag_AddressReader AddressReaderState{ acc: acc, col_ptr: col_ptr };
    return st;
  endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== AddressWriter ==================
interface AddressWriter_IFC;
  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot s);
  method Bool active();
endinterface

module mkAddressWriter#(
  Vector#(ADDRESS_WRITER_NUM_INPUTS,  FIFOF#(ChannelMessage))  input_fifos,
  Vector#(ADDRESS_WRITER_NUM_OUTPUTS, FIFOF#(ChannelMessage))   output_fifos
) (AddressWriter_IFC);

  Reg#(Bool)       allocated   <- mkReg(False);
  Reg#(SubUnitID)   id          <- mkReg(0);
  Reg#(Int#(32))   input_idx   <- mkReg(0);
  Reg#(Int#(32))   output_idx  <- mkReg(0);
  Reg#(PortID)  target_pid  <- mkReg(0);

  FIFOF#(ChannelMessage) input_fifo  = input_fifos[input_idx];
  FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

  Wire#(Bool) activityWire <- mkDWire(False);

  Reg#(StreamID) incorrect_sid <- mkReg(InstructionIdx { id: 0, compute_type: ComputeType_IO });

  Reg#(UInt#(64)) cc <- mkReg(0);
  rule incr_cycle; cc <= cc + 1; endrule

  // For now: pass-through (sink/source semantics can be specialized later)
  rule fwd_data if (allocated &&& input_fifo.first.body matches tagged Tag_Data .current);
    print_debug(cc, "mkAddressWriter", id);
    input_fifo.deq;
    enq(output_fifo, tagged Tag_Data current, "mkAddressWriter", id, cc, 0,
        GlobalPortID{sid: incorrect_sid, pid: target_pid});
    activityWire <= True;
  endrule

  rule fwd_end if (allocated &&& input_fifo.first.body matches tagged Tag_EndToken);
    print_debug(cc, "mkAddressWriter", id);
    input_fifo.deq;
    enq(output_fifo, tagged Tag_EndToken, "mkAddressWriter", id, cc, 0,
        GlobalPortID{sid: incorrect_sid, pid: target_pid});
  endrule

  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
    if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AddressWriter .x) begin
      allocated  <= True;
      id         <= x.id;
      input_idx  <= x.input_idx;
      output_idx <= x.output_idx;
      target_pid <= x.target_pid;
    end else begin
      allocated <= False;
    end
    Maybe#(ReconfigurableIOUnitState) st = tagged Invalid;
    if (allocated) st = tagged Valid tagged Tag_AddressWriter AddressWriterState{};
    return st;
  endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== SelectGen ==================
interface SelectGen_IFC;
  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot s);
  method Bool active();
endinterface

module mkSelectGen#(
  Vector#(SELECT_GEN_NUM_INPUTS,  FIFOF#(ChannelMessage))  input_fifos,
  Vector#(SELECT_GEN_NUM_OUTPUTS, FIFOF#(ChannelMessage))   output_fifos
) (SelectGen_IFC);

  Reg#(Bool)       allocated   <- mkReg(False);
  Reg#(SubUnitID)   id          <- mkReg(0);
  Reg#(UInt#(32))  rank        <- mkReg(0);
  Reg#(Int#(32))   input_idx   <- mkReg(0);
  Reg#(Int#(32))   output_idx  <- mkReg(0);
  Reg#(PortID)  target_pid  <- mkReg(0);

  FIFOF#(ChannelMessage) input_fifo  = input_fifos[input_idx];
  FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

  Wire#(Bool) activityWire <- mkDWire(False);

  Reg#(StreamID) incorrect_sid <- mkReg(InstructionIdx { id: 0, compute_type: ComputeType_IO });

  Reg#(UInt#(64)) cc <- mkReg(0);
  rule incr_cycle; cc <= cc + 1; endrule

  // For now: pass-through; later use rank to shape selects
  rule fwd_data if (allocated &&& input_fifo.first.body matches tagged Tag_Data .current);
    print_debug(cc, "mkSelectGen", id);
    input_fifo.deq;
    enq(output_fifo, tagged Tag_Data current, "mkSelectGen", id, cc, 0,
        GlobalPortID{sid: incorrect_sid, pid: target_pid});
    activityWire <= True;
  endrule

  rule fwd_end if (allocated &&& input_fifo.first.body matches tagged Tag_EndToken);
    print_debug(cc, "mkSelectGen", id);
    input_fifo.deq;
    enq(output_fifo, tagged Tag_EndToken, "mkSelectGen", id, cc, 0,
        GlobalPortID{sid: incorrect_sid, pid: target_pid});
  endrule

  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
    if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_SelectGen .x) begin
      allocated  <= True;
      id         <= x.id;
      input_idx  <= x.input_idx;
      output_idx <= x.output_idx;
      rank       <= x.rank;
      target_pid <= x.target_pid;
    end else begin
      allocated <= False;
    end
    Maybe#(ReconfigurableIOUnitState) st = tagged Invalid;
    if (allocated) st = tagged Valid tagged Tag_SelectGen SelectGenState{};
    return st;
  endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== DynOffChipLoad ==================
interface DynOffChipLoad_IFC;
  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot s);
  method Bool active();
endinterface

module mkDynOffChipLoad#(
  Vector#(DYN_OFF_CHIP_LOAD_NUM_INPUTS,  FIFOF#(ChannelMessage))  input_fifos,
  Vector#(DYN_OFF_CHIP_LOAD_NUM_OUTPUTS, FIFOF#(ChannelMessage))   output_fifos
) (DynOffChipLoad_IFC);

  Reg#(Bool)       allocated   <- mkReg(False);
  Reg#(SubUnitID)   id          <- mkReg(0);
  Reg#(Int#(32))   input_idx   <- mkReg(0);
  Reg#(Int#(32))   output_idx  <- mkReg(0);
  Reg#(PortID)  target_pid  <- mkReg(0);

  FIFOF#(ChannelMessage) input_fifo  = input_fifos[input_idx];
  FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

  Wire#(Bool) activityWire <- mkDWire(False);

  Reg#(StreamID) incorrect_sid <- mkReg(InstructionIdx { id: 0, compute_type: ComputeType_IO });

  Reg#(UInt#(64)) cc <- mkReg(0);
  rule incr_cycle; cc <= cc + 1; endrule

  rule fwd_data if (allocated &&& input_fifo.first.body matches tagged Tag_Data .current);
    print_debug(cc, "mkDynOffChipLoad", id);
    input_fifo.deq;
    enq(output_fifo, tagged Tag_Data current, "mkDynOffChipLoad", id, cc, 0,
        GlobalPortID{sid: incorrect_sid, pid: target_pid});
    activityWire <= True;
  endrule

  rule fwd_end if (allocated &&& input_fifo.first.body matches tagged Tag_EndToken);
    print_debug(cc, "mkDynOffChipLoad", id);
    input_fifo.deq;
    enq(output_fifo, tagged Tag_EndToken, "mkDynOffChipLoad", id, cc, 0,
        GlobalPortID{sid: incorrect_sid, pid: target_pid});
  endrule

  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) allocate(ReconfigurableIOUnitSnapshot snapshot);
    if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_DynOffChipLoad .x) begin
      allocated  <= True;
      id         <= x.id;
      input_idx  <= x.input_idx;
      output_idx <= x.output_idx;
      target_pid <= x.target_pid;
    end else begin
      allocated <= False;
    end
    Maybe#(ReconfigurableIOUnitState) st = tagged Invalid;
    if (allocated) st = tagged Valid tagged Tag_DynOffChipLoad DynOffChipLoadState{};
    return st;
  endmethod

    method Bool active();
        return activityWire;
    endmethod
endmodule

// ================== Wrapper ==================
interface ReconfigurableIOUnit_IFC;
  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) configure(ReconfigurableIOUnitSnapshot new_config);
  method Bool active();
endinterface

module mkReconfigurableIOUnit#(
  Vector#(NUM_INPUTS,  FIFOF#(ChannelMessage)) inputs,
  Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessage)) outputs
) (ReconfigurableIOUnit_IFC);

  let address_reader    <- mkAddressReader(inputs, outputs);
  let address_writer    <- mkAddressWriter(inputs, outputs);
  let select_gen        <- mkSelectGen(inputs, outputs);
  let dyn_off_chip_load <- mkDynOffChipLoad(inputs, outputs);

  method ActionValue#(Maybe#(ReconfigurableIOUnitState)) configure(ReconfigurableIOUnitSnapshot new_config);
    let ar_old <- address_reader.allocate(new_config);
    let aw_old <- address_writer.allocate(new_config);
    let sg_old <- select_gen.allocate(new_config);
    let dl_old <- dyn_off_chip_load.allocate(new_config);

    Maybe#(ReconfigurableIOUnitState) keep = tagged Invalid;
    if (ar_old matches tagged Valid .c)      keep = ar_old;
    else if (aw_old matches tagged Valid .c) keep = aw_old;
    else if (sg_old matches tagged Valid .c) keep = sg_old;
    else if (dl_old matches tagged Valid .c) keep = dl_old;

    return keep;
  endmethod

  method Bool active();
        return address_reader.active() || address_writer.active() || select_gen.active() || dyn_off_chip_load.active();
    endmethod
endmodule
