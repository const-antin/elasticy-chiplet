#!/bin/sh
set -eu
cd "$(dirname "$0")"
mkdir -p out/scc out/pairs
"${GHC:-ghc}" -O2 -i. -outputdir out/scc Main.hs -o out/check
out/check
"${GHC:-ghc}" -O2 -outputdir out/pairs Pairs.hs -o out/check-pairs
out/check-pairs
