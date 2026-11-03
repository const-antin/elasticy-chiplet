module Main where
import qualified Data.Map as M
import qualified Data.Set as S
import Data.List(permutations,subsequences,sortOn)
import Control.Monad(forM_,unless)
allPairs [] = []
allPairs (x:xs) = concat [[(x,y),(y,x)] | y <- xs] ++ allPairs xs
old ns relations = filter (\(a,b) -> case (a,b) of
  (Just x,Just y) -> S.member (x,y) relations
  _ -> False) (allPairs ns)
new ns relations =
  let ranks = M.fromList [(r,i) | (i,Just r) <- zip [0::Int ..] ns]
      candidates = [((min i j,max i j,if i<j then (0::Int) else 1),(Just r1,Just r2))
        | (r1,r2) <- S.toList relations, Just i <- [M.lookup r1 ranks],Just j <- [M.lookup r2 ranks],i/=j]
  in map snd (sortOn fst candidates)
main = do
  let orders = permutations [Just 0,Nothing,Just 1,Just 2]
      relations = map S.fromList (subsequences [(a,b) | a<-[0..3::Int],b<-[0..3]])
  forM_ orders $ \ns -> forM_ relations $ \rs ->
    unless (old ns rs == new ns rs) (error (show(ns,rs)))
  putStrLn "PASS: exact edge-removal order across 24 component orderings and 65,536 relation sets, including self edges, non-Exec nodes and outside-component endpoints"
