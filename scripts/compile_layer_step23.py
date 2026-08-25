#!/usr/bin/env python3
"""CompileLayer.txt steps 2-3 on a generated PackedConfigs.bsv.

Step 2: every `file_path_id` becomes -1, except the three SelectGens, which
are remapped 90->1, 91->2, 92->3 so `pathForId` resolves them to the real
1.hex / 2.hex / 3.hex selector-mask files.
Step 3: any `Tag_KVWrite` io entry becomes `tagged Invalid` (the KVWrite node
is known-buggy as of Aug 20). A no-op on graphs that emit none.
"""
import re, sys, shutil

SELECTGEN_REMAP = {90: 1, 91: 2, 92: 3}

def main(path):
    shutil.copyfile(path, path + ".pre_step23")
    src = open(path).read()

    # Step 2. Remap the SelectGen ids first, via a sentinel that the
    # blanket -1 rewrite below cannot match, then restore.
    for old, new in SELECTGEN_REMAP.items():
        pat = r"(Tag_SelectGen SelectGenCfg \{[^}]*file_path_id: )%d\b" % old
        src, n = re.subn(pat, lambda m: m.group(1) + "@@%d@@" % new, src)
        assert n == 1, f"expected exactly 1 SelectGen with file_path_id {old}, found {n}"

    src, blanked = re.subn(r"file_path_id: -?\d+", "file_path_id: -1", src)

    src, restored = re.subn(r"file_path_id: @@(\d+)@@",
                            lambda m: "file_path_id: " + m.group(1), src)
    assert restored == len(SELECTGEN_REMAP), restored

    # Step 3. Neutralize KVWrite.
    kv = len(re.findall(r"tagged Valid \(tagged Tag_KVWrite", src))
    src = re.sub(r"tagged Valid \(tagged Tag_KVWrite KVWriteCfg\{[^}]*\}\)",
                 "tagged Invalid", src)

    open(path, "w").write(src)
    print(f"step2: {blanked - len(SELECTGEN_REMAP)} file_path_id -> -1, "
          f"{len(SELECTGEN_REMAP)} SelectGen remapped {SELECTGEN_REMAP}")
    print(f"step3: {kv} Tag_KVWrite -> tagged Invalid")

if __name__ == "__main__":
    main(sys.argv[1])
