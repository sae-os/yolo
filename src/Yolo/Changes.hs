module Yolo.Changes where

import Control.Monad (foldM, unless)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Data.Text (Text)
import qualified Data.Text as T
import Yolo.Baseline
import Yolo.Diagnostic
import Yolo.Sexp
import Yolo.Span

data Change = Change {location :: Span, target, source, revision :: Text, requires, peers :: S.Set Id} deriving (Eq, Show)
type Changes = M.Map Id Change
type Choices = M.Map Id Id

decodeChanges :: Baseline -> Sexp -> Either Diagnostic (Changes, Choices)
decodeChanges (Baseline _ projects) (Sexp root node) = case node of
  List (Sexp _ (Atom "integration") : Sexp _ (List [Sexp _ (Atom "format"), Sexp _ (Atom "1")]) : items) -> do
    (cs, rs) <- foldM add (M.empty, M.empty) items
    mapM_ (check cs) (M.toList cs)
    mapM_ (resolve cs) (M.toList rs)
    pure (cs, rs)
  _ -> Left (at root "E500" "expected (integration (format 1) ...)")
 where
  check cs (name, c) = mapM_ (\n -> unless (n /= name && M.member n cs) (Left (at (location c) "E501" ("unknown or self reference: " ++ T.unpack n)))) (requires c <> peers c)
  resolve cs (p, n) = unless (fmap target (M.lookup n cs) == Just p) (Left (at root "E502" "source must name a change for its project"))
  add (cs, rs) (Sexp s form) = case form of
    List [Sexp _ (Atom "resolve-source"), Sexp _ (Quoted p), Sexp _ (List [Sexp _ (Atom "from"), Sexp _ (Quoted n)])] | M.notMember p rs -> Right (cs, M.insert p n rs)
    List (Sexp _ (Atom "change") : Sexp _ (Quoted n) : fs) | validId n && M.notMember n cs -> do
      fields <- foldM field M.empty fs
      let values k = M.findWithDefault S.empty k fields
          single k = case S.toList (values k) of
            [x] -> Right x
            _ -> Left (at s "E505" ("expected one " ++ T.unpack k))
      p <- single "project"
      obj <- single "commit"
      original <- maybe (Left (at s "E506" "unknown project")) Right (M.lookup p projects)
      url <- if M.member "remote" fields then single "remote" else Right (remote original)
      unless (validPin obj && validRemote url) (Left (at s "E507" "invalid full commit or source URL"))
      let c = Change s p url obj (values "depends-on") (values "test-with")
      pure (M.insert n c cs, rs)
    _ -> Left (at s "E508" "invalid or duplicate change or resolution")
  field m (Sexp s form) = case form of
    List [Sexp _ (Atom k), Sexp _ (Quoted v)] | k `elem` ["project", "commit", "remote", "test-with", "depends-on"] && maybe True (S.notMember v) (M.lookup k m) -> Right (M.insertWith S.union k (S.singleton v) m)
    _ -> Left (at s "E509" "unknown, malformed or repeated change field")
