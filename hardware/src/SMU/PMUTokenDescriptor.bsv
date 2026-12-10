package PMUTokenDescriptor;

import Parameters::*;
import Types::*;

// Only the token-out vocabulary, never a tile-width channel-message union.
// Shuffle selectors are one-hot masks over 128 buckets in both backends.
typedef union tagged {
    Ref Reference;
    UInt#(7) ShuffleBucket;
    void End;
} PMUTokenPayload deriving (Bits, Eq, FShow);

typedef struct {
    PMUTokenPayload payload;
    StopToken stop;
    TileSt tile_stop;
    GlobalPortID id;
} PMUTokenDescriptor deriving (Bits, Eq, FShow);

// Reject unexpected messages rather than silently truncating their payload.
function Maybe#(PMUTokenDescriptor) compactPMUToken(ChannelMessageBits bits);
    ChannelMessage cm = unpack(bits);
    Maybe#(PMUTokenDescriptor) result = tagged Invalid;
    case (cm.body) matches
        tagged Tag_EndToken: result = tagged Valid PMUTokenDescriptor {
            payload: tagged End, stop: 0, tile_stop: 0, id: cm.id };
        tagged Tag_Data {.d, .st, .tst}: begin
            case (d) matches
                tagged Tag_Ref .ref_value: result = tagged Valid PMUTokenDescriptor {
                    payload: tagged Reference ref_value, stop: st, tile_stop: tst, id: cm.id };
                tagged Tag_Tile .tile: begin
                    // Encode the asserted bit, then validate against the entire
                    // tile. This rejects zero/multiple/high bits without a wide
                    // constant-case mux (unsupported by Bluesim C++ switches).
                    Bit#(7) bucket = 0;
                    for (Integer i = 0; i < 128; i = i + 1)
                        bucket = bucket | (tile[i] == 1 ? fromInteger(i) : 0);
                    Tile mask = 1 << bucket;
                    if (tile == mask)
                        result = tagged Valid PMUTokenDescriptor {
                            payload: tagged ShuffleBucket unpack(bucket),
                            stop: st, tile_stop: tst, id: cm.id };
                end
            endcase
        end
    endcase
    return result;
endfunction

function ChannelMessageBits expandPMUToken(PMUTokenDescriptor token);
    ChannelMessageBody body = tagged Tag_EndToken;
    case (token.payload) matches
        tagged Reference .ref_value: body = tagged Tag_Data tuple3(
            tagged Tag_Ref ref_value, token.stop, token.tile_stop);
        tagged ShuffleBucket .bucket: begin
            Tile mask = 1 << bucket;
            body = tagged Tag_Data tuple3(tagged Tag_Tile mask, token.stop, token.tile_stop);
        end
        tagged End: body = tagged Tag_EndToken;
    endcase
    return pack(ChannelMessage { body: body, id: token.id });
endfunction

endpackage
