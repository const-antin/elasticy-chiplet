package BankedMemoryIfc;

import Types::*;
import Parameters::*;

// Store whole tile + stop token in one word (shared typedefs if you want)
typedef Tuple2#(StopToken, Tile) EntryT;
typedef Bit#(ENTRY_W) EntryBits;

interface BankedMemory_IFC;
  method Action write(SET_INDEX set, FRAME_INDEX frame, TaggedTile tile);
  method Action readReq(SET_INDEX set, FRAME_INDEX frame);
  method ActionValue#(TaggedTile) readRsp;
endinterface

endpackage