module Yolo.Saved (decodePlan, limit) where

import Control.Monad (unless)
import Data.Aeson
import Data.Aeson.Types (Parser, parseEither)
import qualified Data.ByteString as B
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import qualified Data.Text as T
import qualified Data.Text.Encoding as E
import Yolo.Baseline
import Yolo.Changes
import Yolo.Distribution
import Yolo.Graph
import Yolo.Plan
import Yolo.Resolve
import Yolo.Sexp (quote)
import Yolo.Span
import Yolo.Validate (loadConfig)

limit :: Int
limit = 16 * 1024 * 1024

-- Require the producer's canonical encoding so duplicate JSON keys cannot disappear.
decodePlan :: B.ByteString -> Either String Plan
decodePlan bytes = do
  unless (B.length bytes <= limit) (Left "oversized plan")
  obj <- eitherDecodeStrict' bytes
  p <- parseEither rebuild obj
  let out = canonical (document p)
  unless (bytes == out || bytes == out <> "\n") (Left "inconsistent or noncanonical plan")
  pure p

rebuild :: Object -> Parser Plan
rebuild o = do
  e <- o .: "execution"
  d <- e .: "distribution"
  dist <- Distribution <$> d .: "remote" <*> d .: "commit" <*> o .: "reasons"
  let good f = maybe (not (null (reasons dist))) f
  unless (good validRemote (originUrl dist) && good validPin (headCommit dist)) (fail "invalid distribution")
  locked <- o .: "baseline"
  let row r = do
        i <- r .: "id"
        l <- maybe (fail "missing pin") pure (M.lookup (i :: Id) locked)
        pure (Object (l <> r))
  rows <- (e .: "projects" :: Parser [Object]) >>= mapM row
  ws <- d .: "workspace"
  base@(Baseline _ projects) <- parseJSON (object ["schema" .= (1 :: Int), "command" .= String "list", "object_format" .= String "sha1", "success" .= True, "locked" .= True, "errors" .= ([] :: [Value]), "workspace" .= (ws :: Id), "projects" .= rows])
  let suite s = do
        n <- s .: "name"
        x <- s .: "executable"
        args <- s .: "arguments"
        pure ("(suite " <> quote n <> " (command " <> T.unwords (map quote (x : args)) <> "))")
  suites <- (e .: "suites" :: Parser [Object]) >>= mapM suite
  cfg <- either (const (fail "invalid suites")) pure (loadConfig (E.encodeUtf8 ("(yolo (format 1)" <> T.concat suites <> ")")))
  let change c = Change (point origin) <$> c .: "project" <*> c .: "remote" <*> c .: "commit" <*> c .: "depends_on" <*> c .: "test_with"
  cs <- o .: "changes" >>= traverse change
  let valid (i, c) = validId i && M.member (target c) projects && validRemote (source c) && validPin (revision c) && all (\n -> n /= i && M.member n cs) (requires c <> peers c)
  unless (all valid (M.toList cs)) (fail "invalid change")
  roots <- o .: "roots"
  order <- either (const (fail "invalid dependency graph")) pure (select cs roots)
  unless (S.fromList order == M.keysSet cs) (fail "selection not closed")
  rs <- o .: "resolutions" >>= traverse (\r -> (,) <$> r .: "change" <*> r .: "via")
  let choices how = M.map fst (M.filter (\(_, v) -> v == (how :: Id) || v == "both") rs)
  effective <- either (const (fail "invalid sources")) pure (resolve base cs (choices "file") (choices "cli"))
  pure (buildPlan cfg dist base roots cs order effective)
