package Unwrap;

import Types::*;
import Parameters::*;

// Unwrap Data union types
function Tile unwrapTile(Data d);
    let result = case (d) matches
        tagged Tag_Tile .t : return tagged Valid t;
        default : return tagged Invalid;
    endcase;
    return fromMaybe(?, result);
endfunction

function Tuple2#(Ref_Inner, Bool) unwrapRef(Data d);
    let result = case (d) matches
        tagged Tag_Ref {.r, .deallocate} : tagged Valid tuple2(r, deallocate);
        default : return tagged Invalid;
    endcase;
    return fromMaybe(?, result);
endfunction

endpackage