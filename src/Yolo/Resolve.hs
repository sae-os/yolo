module Yolo.Resolve where

import qualified Data.Map.Strict as M
import qualified Data.Set as S
import qualified Data.Text as T
import Yolo.Baseline
import Yolo.Changes
import Yolo.Diagnostic

data Effective = Effective {original :: Project, url, commit :: T.Text, decision :: Maybe (Id, T.Text)} deriving (Show, Eq)

resolve :: Baseline -> Changes -> Choices -> Choices -> Either Diagnostic (M.Map Id Effective)
resolve (Baseline _ projects) selected files cli
  | not (M.null (M.difference cli projects)) = Left (problem "E512" "unknown project in source choice")
  | otherwise = M.traverseWithKey choose projects
 where
  groups = M.fromListWith (++) [(target c, [(n, c)]) | (n, c) <- M.toDescList selected]
  choose p base = case M.findWithDefault [] p groups of
    []
      | M.member p cli -> Left (problem "E513" "source choice for an unselected project")
      | otherwise -> Right (Effective base (remote base) (pin base) Nothing)
    rows@((firstName, c) : rest) ->
      let override = M.lookup p cli
          declared = M.lookup p files
          conflict msg = Left ((at (location c) "E514" (msg ++ " for " ++ T.unpack p ++ ": " ++ T.unpack (T.intercalate ", " (map fst rows)))){related = [(location x, T.unpack n) | (n, x) <- rest]})
          use n how = case lookup n rows of
            Nothing -> conflict "source choice does not name a selected change"
            Just x -> Right (Effective base (source x) (revision x) (Just (n, how)))
       in if any ((/= revision c) . revision . snd) rest
            then conflict "incompatible commits"
            else
              if S.size (S.fromList (map (source . snd) rows)) == 1
                then
                  if override /= Nothing then conflict "unused CLI source choice" else Right (Effective base (source c) (revision c) Nothing)
                else case (declared, override) of
                  (Just a, Just b)
                    | a == b -> use a "both"
                    | otherwise -> conflict "contradictory source choices"
                  (Just n, Nothing) -> use n "file"
                  (Nothing, Just n) -> use n "cli"
                  _ -> conflict ("different remotes, select --source " ++ T.unpack p ++ "=" ++ T.unpack firstName)
