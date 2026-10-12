module Main where
import qualified SCC as New
import qualified OldSCC as Old
import Data.Bits
import Control.Monad
import Control.Exception (evaluate)
import Control.DeepSeq (force)
import System.CPUTime
import Text.Printf
main :: IO ()
main = do
  forM_ [0..65535 :: Int] $ \mask -> do
    let g = [(i,[j | j <- [0..3],testBit mask (i*4+j)]) | i <- [0..3 :: Int]]
    unless (New.tsort g == Old.tsort g && New.getCycles g == Old.getCycles g && New.scc g == Old.scc g)
      (error ("SCC mismatch: " ++ show g))
  putStrLn "PASS: exact ordering and cycle results match on all 65,536 directed four-vertex graphs"
  let g = [(i,if i == 20000 then [i] else [i+1]) | i <- [0..20000 :: Int]]
  t0 <- getCPUTime
  expected <- evaluate $ force $ Old.getCycles g
  t1 <- getCPUTime
  actual <- evaluate $ force $ New.getCycles g
  t2 <- getCPUTime
  unless (actual == expected) (error "large graph mismatch")
  printf "20,001-node graph: original %.3fs, patched %.3fs\n" (fromIntegral (t1-t0)/1e12 :: Double) (fromIntegral (t2-t1)/1e12 :: Double)
