package CacheGrantDecode;
// Published bridge ABI v6-v8 stores read/write masks in the second u32 word.
// Keep worker and L2 decoding identical; reject unsupported mask bits at ingress.
function Bit#(8) cacheReadGrants(Bit#(2112) command);
    return command[39:32];
endfunction
function Bit#(8) cacheWriteGrants(Bit#(2112) command);
    return command[47:40];
endfunction
endpackage
