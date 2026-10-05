"""Read-only exact physical-origin/st/End verification; no numerical workload claim."""
import re

def classify(observed_exit, text):
    if type(observed_exit) is not int or observed_exit != 0:
        raise ValueError("requires an actual observed zero native exit")
    return verify(text)

def verify(text):
    if re.search(r"\b(?:FAIL|FAILED|FATAL|ERROR)\b|HARD TIMEOUT|MISMATCH",text,re.I):
        raise ValueError("native failure marker")
    tiles=re.findall(r"^\[cc (\d+)\] OUT\[(\d+)\]: idx=(\d+) st=(\d+)  \(expect idx=(\d+) st=(\d+)\)$",text,re.M)
    if len(tiles)!=4096:raise ValueError("must contain exactly4096 accepted tiles")
    for ordinal,(cycle,i,index,stop,printed_index,printed_stop) in enumerate(tiles):
        expected=(ordinal%1024//4)*16+(ordinal//1024)*4+ordinal%4
        expected_stop=7 if ordinal==4095 else 2 if ordinal%1024==1023 else 1 if ordinal%4==3 else 0
        if (int(i),int(index),int(stop),int(printed_index),int(printed_stop))!=(ordinal,expected,expected_stop,expected,expected_stop):
            raise ValueError("origin/physical stop/ordinal mismatch")
    ends=re.findall(r"^\[cc (\d+)\] OUT: STANDALONE END TOKEN \(after (\d+) tiles so far\)$",text,re.M)
    if len(ends)!=1 or int(ends[0][1])!=4096 or int(ends[0][0])<=int(tiles[-1][0]):raise ValueError("End boundary mismatch")
    backing=re.findall(r"^Backing reads=(\d+) writes=(\d+)$",text,re.M)
    refs=re.findall(r"^Replayed refs=(\d+) reference Ends=(\d+)$",text,re.M)
    if len(backing)!=1 or min(map(int,backing[0]))<=0:raise ValueError("missing physical backing traffic")
    if len(refs)!=1 or int(refs[0][0])<=0 or int(refs[0][1])!=1:raise ValueError("reference closure mismatch")
    marker="PASS PMUParallel256Heads tiles=4096 origin/st/End/quiet256/backpressure"
    if text.splitlines().count(marker)!=1:raise ValueError("missing unique PASS")
    return {"tiles":4096,"data_end_count":1,"reference_end_count":1,"backing_reads":int(backing[0][0]),"backing_writes":int(backing[0][1]),"references":int(refs[0][0]),"scope":"physical origins/st/End/backing diagnostic only"}

def main():
    import argparse
    import json
    from pathlib import Path
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('log', type=Path)
    parser.add_argument('--observed-exit', type=int, required=True)
    args = parser.parse_args()
    print(json.dumps(classify(args.observed_exit, args.log.read_text()), indent=2))

if __name__ == '__main__':
    main()
