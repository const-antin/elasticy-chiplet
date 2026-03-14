package BankedMemoryIfc;

import Types::*;
import PMUTypes::*;
import Parameters::*;

// Store whole tile + stop token in one word (shared typedefs if you want)
typedef Tuple2#(StopToken, Tile) EntryT;
typedef TMul#(TILE_SIZE, TILE_SIZE) TILE_ELEMS;
typedef TMul#(TILE_ELEMS, SCALAR_W) TILE_W;
typedef TAdd#(STOPTOKEN_W, TILE_W) ENTRY_W;
typedef Bit#(ENTRY_W) EntryBits;

interface BankedMemory_IFC;
  method Action write(SET_INDEX set, FRAME_INDEX frame, PMUTaggedTile tile);
  method Action readReq(SET_INDEX set, FRAME_INDEX frame);
  method ActionValue#(PMUTaggedTile) readRsp;
endinterface

endpackage