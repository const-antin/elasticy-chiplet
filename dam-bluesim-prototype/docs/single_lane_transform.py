"""Remove the second physical mesh lane from the retained VC router source."""
import re

def transform_router(s):
    def sub(pattern, replacement='', count=None, flags=0):
        nonlocal s
        s,n=re.subn(pattern,replacement,s,flags=flags)
        if count is not None: assert n==count,(pattern,n,count)
    # Remove the four lane-1 arbiters and their independent handshakes.
    sub(r'    (?:\(\* fire_when_enabled \*\)\s*)?rule route_to_(?:top|bottom|left|right)_1\b.*?endrule',count=4,flags=re.S)
    sub(r'    \(\* fire_when_enabled \*\) rule (?:top|bottom|left|right)_deq1\b.*?endrule',count=4)
    sub(r'    interface SendCommit out_(?:top|bottom|left|right)_1;.*?endinterface',count=4,flags=re.S)
    sub(r'^.*interface SendCommit#\(VCFlit#\(data_t\)\) out_(?:(?:top|bottom|left|right)_)?1;\n',count=5,flags=re.M)
    sub(r'^.*interface out_1 = .*;\n',count=4,flags=re.M)
    sub(r'^.*method Action put_(?:(?:top|bottom|left|right)_)?b\(.*\n',count=13,flags=re.M)
    # Remove all 16 second-bank FIFOs and their dequeue wires/rules.
    sub(r'FIFOF#\(VCFlit#\(data_t\)\) [tblr][0-3]b <- mkFIFOF;',count=16)
    sub(r'PulseWire [tblr][0-3]b_deq <- mkPulseWireOR;',count=16)
    sub(r'    \(\* fire_when_enabled \*\) rule do_deq_[tblr][0-3]b\b.*?endrule',count=16)
    sub(r'\d+:\s*[tblr][0-3]b_deq.send;',count=16)
    sub(r'RWire#\(VCFlit#\(data_t\)\) out_(?:top|bottom|left|right)_rw1 <- mkRWire;\s*RWire#\(Bit#\(6\)\) out_(?:top|bottom|left|right)_sel1 <- mkRWire;',count=4)
    sub(r'PulseWire (?:top|bottom|left|right)_ack_pw1 <- mkPulseWireOR;',count=4)
    # Ejection arbiters must no longer consider removed FIFO banks.
    sub(r'ne\([tblr][0-3]b,geEj[0-3]\)\|\|',count=64)
    sub(r'^\s*else if \(ne\([tblr][0-3]b,geEj[0-3]\)\) begin[^\n]*\n',count=64,flags=re.M)
    # Every source uses the surviving lane; remove the flow-parity binding.
    sub(r'    // Sublane binding\..*?    // Eject predicate:', '    // All source ports share the single mesh lane.\n    // Eject predicate:',count=1,flags=re.S)
    sub(r'neX\((e[0-3]),(g[TBLR]),0\)',r'ne(\1,\2)')
    # Independent physical connections now have one transfer rule each.
    sub(r'            rule connect_(?:data|credit)_(?:right|left|down|up)_1;.*?endrule',count=8,flags=re.S)
    sub(r'^.*Vector#.*(?:right|left|down|up)_util_b = newVector;\n',count=4,flags=re.M)
    sub(r'(?:right|left|down|up)_util_b\[sy\]\[sx\] <- mkConfigReg\(0\);',count=4)
    sub(r' \+ (?:right|left|down|up)_util_b\[iy\]\[ix\]',count=4)
    s=s.replace('if (dem > 2)', 'if (dem > 1)')
    # Replace obsolete architecture comments, retaining existing debug selector IDs.
    sub(r'// VCRouter: XY router.*?// ============================================================================', '// VCRouter: XY router with four VCs and one physical lane per direction.\n// Each mesh link and each external port transfers at most one flit per cycle.\n// ============================================================================',count=1,flags=re.S)
    sub(r'    // 36 input FIFOs:.*?    FIFOF#', '    // 20 input FIFOs: 4 directions x 4 VCs + 4 external ports.\n    FIFOF#',count=1,flags=re.S)
    sub(r'    // FIFO index encoding.*?    RWire#', '    // Debug selector IDs retain gaps where the removed b banks used to be.\n    RWire#',count=1,flags=re.S)
    sub(r'    // ==== Lane 1.*?\n(?=    //)', '', flags=re.S)
    s=s.replace('// Separate deq rules per lane avoid BSC intra-method conflicts.', '// Dequeues are decoupled from route selection.')
    s='\n'.join(line.rstrip() for line in s.splitlines())+'\n'
    for pattern in [r'\b[tblr][0-3]b\b',r'flowLane',r'neX\(',r'out_(?:top|bottom|left|right)_1',r'put_(?:top|bottom|left|right)_b',r'\b\w+_util_b\b',r'\b\w+_rw1\b']:
        assert not re.search(pattern,s),pattern
    assert len(re.findall(r'FIFOF#\(VCFlit#\(data_t\)\) [tblre][0-3]a?\s*<- mkFIFOF;',s))==20
    s=s.replace('// Mirrors the intra-chip connect rules: output lane 0/1 (SendCommit) and the two\n// input sublanes a/b (put). Lane 0 feeds the neighbor\'s sublane a, lane 1 -> b.', '// One SendCommit output feeds the neighbor input. Existing out_0/put_a names\n// are retained for the sole physical lane.')
    s=s.replace('// ==== Lane 0 routing rules', '// ==== Single-lane routing rules')
    s=s.replace('// ==== Ack deq rules: separate rules per lane avoid BSC intra-method conflict ====\n    // PulseWireOR.send is CF across rules, so both lane deq rules can fire in parallel.', '// ==== Acknowledgments dequeue the selected FIFO for each direction ====')
    s=s.replace('// Per-lane SendCommit output interfaces (mesh directions)', '// Single-lane SendCommit output interfaces (mesh directions)')
    s=s.replace('// ---- Per-sublane put methods (independent guards) ----', '// ---- Single-lane input methods ----')
    return s
