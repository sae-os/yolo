module Yolo.Distribution where

import Data.List (isPrefixOf)
import qualified Data.Map.Strict as M
import qualified Data.Text as T
import System.Environment (getEnvironment)
import System.Exit (ExitCode (..))
import System.IO.Error (tryIOError)
import System.Process
import Yolo.Baseline

data Distribution = Distribution {originUrl, headCommit :: Maybe T.Text, reasons :: [T.Text]} deriving (Show, Eq)

dirty :: [String] -> String -> Bool
dirty managed = any relevant . T.splitOn "\0" . T.pack
 where
  relevant row
    | T.null row = False
    | T.take 2 row /= "??" = True
    | otherwise = not (any owns (".mess" : managed))
   where
    file = T.unpack (T.drop 3 row)
    owns dir = file == dir || (dir ++ "/") `isPrefixOf` file

inspect :: FilePath -> FilePath -> Baseline -> IO Distribution
inspect root config (Baseline _ ps) = do
  environment <- getEnvironment
  let git args = do
        let opts = ["--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"]
            clean = ("GIT_NO_LAZY_FETCH", "1") : filter (not . isPrefixOf "GIT_" . fst) environment
        result <- tryIOError (readCreateProcessWithExitCode ((proc "git" (opts ++ args)){cwd = Just root, env = Just clean}) "")
        pure $ case result of
          Right (ExitSuccess, out, _) -> Just out
          _ -> Nothing
      value valid out = case lines out of
        [x] | valid (T.pack x) -> Just (T.pack x)
        _ -> Nothing
  prefix <- git ["rev-parse", "--show-prefix"]
  if prefix /= Just "\n"
    then pure (Distribution Nothing Nothing ["unknown_distribution_root"])
    else do
      rev <- git ["rev-parse", "--verify", "HEAD^{commit}"]
      url <- git ["config", "--get", "remote.origin.url"]
      status <- git ["status", "--porcelain=v1", "--no-renames", "--ignore-submodules=none", "-z", "-uall"]
      tracked <- git ["--literal-pathspecs", "ls-files", "--error-unmatch", "--", config, "manifest.sexp", "manifest.lock"]
      endRev <- git ["rev-parse", "--verify", "HEAD^{commit}"]
      let h = rev >>= value validPin
          u = url >>= value validRemote
          paths = map (T.unpack . path) (M.elems ps)
          why =
            ["unknown_commit" | h == Nothing || rev /= endRev] ++ ["unknown_origin" | u == Nothing] ++ ["untracked_inputs" | tracked == Nothing] ++ case status of
              Nothing -> ["unknown_status"]
              Just rows -> ["local_changes" | dirty paths rows]
      pure (Distribution u h why)
