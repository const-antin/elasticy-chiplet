module Main where
import qualified SCCOriginal as O
import qualified SCCPatched as P
import Data.Bits(testBit)
import Control.Monad(forM_, unless)
import System.CPUTime
import Control.Exception(evaluate)
main = do
  let graphs = [[(v,[w | w <- [0..3],testBit mask (v*4+w)]) | v <- [0..3]] | mask <- [0..65535::Int]]
      extras = [[(1,[2,3,4]),(5,[3,2,4])],[(0,[0,0,1]),(1,[])],[(0,[1,1]),(1,[0])],[]]
  forM_ (graphs ++ extras) $ \g -> unless (O.otsort g == P.otsort g && O.tsort g == P.tsort g) (error (show g))
  putStrLn "PASS: exact old/new fallback and public sorter outputs on all 65,536 four-node graphs plus missing-vertex and duplicate-edge cases"
  let big = [(v,if v==0 then [0] else [v-1]) | v <- [0..19999::Int]]
  t0 <- getCPUTime
  a <- evaluate (length (show (O.otsort big)))
  t1 <- getCPUTime
  b <- evaluate (length (show (P.otsort big)))
  t2 <- getCPUTime
  unless (a==b) (error "benchmark mismatch")
  print ("seconds old/new",fromIntegral(t1-t0)/1e12::Double,fromIntegral(t2-t1)/1e12::Double)
