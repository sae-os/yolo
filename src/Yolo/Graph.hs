module Yolo.Graph (select) where

import qualified Data.Map.Strict as M
import qualified Data.Set as S
import qualified Data.Text as T
import Yolo.Baseline
import Yolo.Changes
import Yolo.Diagnostic

-- Fixed point over forward requirements and undirected test links.
select :: Changes -> S.Set Id -> Either Diagnostic [Id]
select cs roots
  | Just missing <- S.lookupMin (roots S.\\ M.keysSet cs) = Left (problem "E510" ("unknown change " ++ T.unpack missing))
  | otherwise = order [] ready deps
 where
  inverse edges = M.fromListWith S.union [(to, S.singleton n) | (n, c) <- M.toList cs, to <- S.toList (edges c)]
  back = inverse peers
  consumers = inverse requires
  expand seen [] = seen
  expand seen (n : ns)
    | S.member n seen = expand seen ns
    | otherwise = let c = cs M.! n in expand (S.insert n seen) (S.toList (requires c <> peers c <> M.findWithDefault S.empty n back) ++ ns)
  deps = M.map requires (M.restrictKeys cs (expand S.empty (S.toList roots)))
  ready = M.keysSet (M.filter S.null deps)
  -- Only prerequisite edges affect topological order.
  order acc queue remaining = case S.minView queue of
    Nothing -> case M.lookupMin remaining of
      Nothing -> Right (reverse acc)
      Just (x, _) -> Left (at (location (cs M.! x)) "E511" ("dependency cycle: " ++ T.unpack (T.intercalate " -> " (traceCycle S.empty [] x))))
    Just (n, rest) ->
      let release (q, m) child = case M.lookup child m of
            Nothing -> (q, m)
            Just links -> let links' = S.delete n links in (if S.null links' then S.insert child q else q, M.insert child links' m)
          (q', m') = S.foldl' release (rest, M.delete n remaining) (M.findWithDefault S.empty n consumers)
       in order (n : acc) q' m'
   where
    traceCycle seen stack n
      | S.member n seen = n : reverse (takeWhile (/= n) stack) ++ [n]
      | otherwise = traceCycle (S.insert n seen) (n : stack) (S.findMin (remaining M.! n))
