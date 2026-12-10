#!/bin/bash
# REGRESSION GATE. Runs naive + FA at the current tree state and asserts completion.
#   usage: regress.sh [label]
# Generates configs serially (Symbolica lock), runs both sims CONCURRENTLY.
# Does NOT touch git state -- whatever is checked out / dirty is what gets tested.
LBL=${1:-gate}
R=/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy-integrated
SP=/private/tmp/claude-501/-Users-nathansobotka-Desktop-Stanford-Kunle-elasticy-integrated-elasticy/28bcfa3d-71f6-48f9-8a41-b67efc840eb3/scratchpad
OUT=$SP/reg_$LBL; mkdir -p $OUT; rm -f $OUT/status
export PATH=/Users/nathansobotka/opt/anaconda3/envs/step_tl/bin:$PATH LC_ALL=C LANG=C
export HWSIM_PLACER_SEED=20260825
: "${ELASTICY_NO_NORM_BUFFER:=1}"; export ELASTICY_NO_NORM_BUFFER

echo "=== REGRESSION GATE [$LBL] $(date +%H:%M:%S) ==="
echo "  elasticy=$(git -C $R/elasticy rev-parse --short HEAD)$(git -C $R/elasticy diff --quiet || echo '+dirty')"
echo "  hwsim   =$(git -C $R/hwsim rev-parse --short HEAD)$(git -C $R/hwsim diff --quiet || echo '+dirty')"
echo "  step_tl =$(git -C $R/step_tl rev-parse --short HEAD)$(git -C $R/step_tl diff --quiet || echo '+dirty')"
echo "  ELASTICY_NO_NORM_BUFFER=$ELASTICY_NO_NORM_BUFFER"
cd $R/hwsim && cargo build --bin pnr > $OUT/cargo.log 2>&1 || { echo "  CARGO FAILED"; echo FAIL > $OUT/status; exit 1; }

retag() { python3 - "$1" <<'PY'
import re,sys
p=sys.argv[1]; s=open(p).read()
s=s.replace('Tag_MetaDataGen MetaDataGenCfg','Tag_SelectGen SelectGenCfg')
seq=[1,2,3]; n=[0]
def fix(m):
    b=m.group(0)
    if n[0]<len(seq): b=re.sub(r'file_path_id: -?\d+', f'file_path_id: {seq[n[0]]}', b); n[0]+=1
    return b
s=re.sub(r'Tag_SelectGen \w+Cfg \{[^}]*\}', fix, s)
parts=re.split(r'(Tag_SelectGen \w+Cfg \{[^}]*\})', s)
for i in range(0,len(parts),2): parts[i]=re.sub(r'file_path_id: -?\d+','file_path_id: -1',parts[i])
open(p,'w').write(''.join(parts))
PY
}

# --- phase 1+2: configs and encode, serial ---
for prog in dynamic_combined_elasticy dynamic_combined_elasticy_fa; do
  OD=$OUT/out_$prog; rm -rf $OD
  cd $R && python scripts/run_flow.py $prog -c -p --out-dir $OD > $OUT/flow_$prog.log 2>&1
  PC=$OD/compiler/graph/PackedConfigs.bsv
  [ -f "$PC" ] || { echo "  $prog: NO CONFIG (pnr failed)"; continue; }
  retag "$PC"
  RD=$OUT/run_$prog; mkdir -p $RD; cp $R/hardware/1.hex $R/hardware/2.hex $R/hardware/3.hex $RD/
  cd $R/elasticy && make lightning TOPFILE="$PC" TOPMODULE=mkPackedConfigsSmoke > $OUT/enc_$prog.log 2>&1
  cp instructions.hex $RD/
  echo "  $prog: cfg=$(stat -f %z $PC)B hex=$(md5 -q $RD/instructions.hex|cut -c1-8) encErrs=$(grep -cE '^Error' $OUT/enc_$prog.log)"
done

# --- phase 3: both sims concurrent ---
for prog in dynamic_combined_elasticy dynamic_combined_elasticy_fa; do
  RD=$OUT/run_$prog; [ -f $RD/instructions.hex ] && ( cd $RD && $R/hardware/build/bin/mkModernHeteroSystemTest_b_sim > $OUT/sim_$prog.log 2>&1 ) &
done
wait

echo "=== VERDICT [$LBL] $(date +%H:%M:%S) ==="
RC=0
for prog in dynamic_combined_elasticy dynamic_combined_elasticy_fa; do
  T=$(LC_ALL=C grep -aoE 'Test complete at cycle [0-9]+|DEADLOCK DETECTED at cycle [0-9]+|ERROR: [A-Za-z ]{0,40}' $OUT/sim_$prog.log 2>/dev/null | tail -1)
  case "$T" in Test\ complete*) M=PASS;; *) M=FAIL; RC=1;; esac
  printf "  %-4s %-32s %s\n" "$M" "$prog" "${T:-<no terminal line>}"
  python3 $SP/hbm_util.py $OUT/sim_$prog.log 2>/dev/null | grep -E "read util|read stall" | sed 's/^/       /'
done
echo "  reference: naive 33,834-34,690   FA 136,372-136,453"
[ $RC -eq 0 ] && echo "  GATE: PASS" || echo "  GATE: FAIL"
echo DONE > $OUT/status
