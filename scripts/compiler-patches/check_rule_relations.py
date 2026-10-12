#!/usr/bin/env python3
"""Compare the actual old/new rrdbFromList bodies and benchmark lazy pair input."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile


def body(path, name):
    source = path.read_text()
    result = source.split('rrdbFromList xs =', 1)[1].split('instance Show RuleRelationDB', 1)[0]
    return f'{name} xs =' + result


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--before', type=Path, required=True)
    p.add_argument('--after', type=Path, required=True)
    p.add_argument('--ghc', default='ghc')
    p.add_argument('--size', type=int, default=1500)
    p.add_argument('--output', type=Path, required=True)
    args = p.parse_args()
    source = '''import qualified Data.Map as M
import qualified Data.Set as S
import Data.List (foldl')
import Control.Exception (evaluate)
import Control.DeepSeq (force)
import System.Environment (getArgs)
data RuleRelationDB = RuleRelationDB (S.Set (Int,Int)) (M.Map (Int,Int) Int) deriving (Eq,Show)
unDB (RuleRelationDB ds cm) = (ds,cm)
'''
    source += body(args.before, 'old') + '\n' + body(args.after, 'new')
    source += '''
main = do
  args <- getArgs
  case args of
    ["check"] -> do
      let opts = [(k,d,v) | k <- [(0,0),(1,0)], d <- [False,True], v <- [Nothing,Just 1,Just 2]]
          cases = concat [sequence (replicate n opts) | n <- [0..4]]
      if all (\\xs -> old xs == new xs) cases then print (length cases) else error "DB changed"
    [mode, count] -> do
      let n = read count
          xs = [((i,j),i==j,if j==i+1 then Just i else Nothing) | i <- [0..n-1], j <- [0..n-1]]
      (ds,cm) <- evaluate $ force $ unDB $ (if mode=="old" then old else new) xs
      print (S.size ds,M.size cm)
    _ -> error "check | old/new size"
'''
    with tempfile.TemporaryDirectory(prefix='check-rule-relations-') as tmp:
        tmp = Path(tmp)
        hs, binary = tmp / 'Check.hs', tmp / 'check'
        hs.write_text(source)
        subprocess.run([args.ghc, '-O2', '-rtsopts', '-package', 'containers', '-package', 'deepseq',
                        str(hs), '-o', str(binary)], check=True, capture_output=True, text=True)
        cases = subprocess.check_output([str(binary), 'check'], text=True).strip()
        report = dict(exact_cases=int(cases), pairs=args.size**2, scope='actual function bodies; synthetic rule relations')
        for mode in ('old', 'new'):
            r = subprocess.run([str(binary), mode, str(args.size), '+RTS', '-s', '-M2G'],
                               check=True, capture_output=True, text=True)
            peak = re.search(r'([\d,]+) bytes maximum residency', r.stderr)
            elapsed = re.search(r'Total\s+time\s+([\d.]+)s', r.stderr)
            report[mode] = dict(result=r.stdout.strip(), max_live_bytes=int(peak[1].replace(',', '')),
                                cpu_seconds=float(elapsed[1]))
        assert report['old']['result'] == report['new']['result']
        args.output.write_text(json.dumps(report, indent=2) + '\n')
        print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
