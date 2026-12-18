module Yolo.Local where

import Control.Monad
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import qualified Data.Set as Set
import System.Directory
import System.FilePath
import System.IO
import Yolo.Storage
import qualified Yolo.Validate as V
import qualified Yolo.Workspace as W

data Mode = Plain | Git | Mess deriving (Show, Eq)
data Source = Source {rootPath :: FilePath, configPath :: FilePath, mode :: Mode, config :: V.Config}

discover :: Maybe FilePath -> IO Source
discover file = do
  let search p = do
        let f = p </> "yolo.sexp"
        here <- exists f
        if here then pure f else if p == takeDirectory p then stop 4 "no yolo.sexp found" else search (takeDirectory p)
  f <- maybe (getCurrentDirectory >>= search) makeAbsolute file
  base <- canonicalizePath (takeDirectory f)
  let cfg = base </> takeFileName f
  bytes <- readBounded cfg
  c <- either (stop 2 . show) pure (V.loadConfig bytes)
  isMess <- exists (base </> ".mess")
  isGit <- exists (base </> ".git")
  when isMess (void (identity (base </> ".mess")))
  pure (Source base cfg (if isMess then Mess else if isGit then Git else Plain) c)

-- Separate the read lock used by MESS status from YOLO's execution lock.
withLocalLock :: Bool -> Source -> IO a -> IO a
withLocalLock preview s action = do
  i <- identity (rootPath s)
  reg <- if preview then registryPath else registry
  let key = show (fst i) ++ "-" ++ show (snd i)
      file = reg </> ("local-" ++ key)
      operation = rootPath s </> ".mess/operation.lock"
  present <- exists file
  reader <- exists operation
  let lock k = if preview && not present then k (pure ()) else private reg >> withLock False file k
  lock $ \check -> do
    matches (identity (rootPath s)) i
    let run = action <* check
    if mode s == Mess && (reader || not preview) then withReader operation run else run

inventory :: Source -> Bool -> IO (String, [Object])
inventory s unlocked
  | mode s /= Mess = pure ("not-applicable", [])
  | otherwise = do
      status <- W.mess (rootPath s) ["status"]
      lockState <- W.str status "lockfile"
      unless (lockState == "valid") $
        if unlocked && elem lockState ["missing", "stale"]
          then hPutStrLn stderr ("warning: " ++ lockState ++ " manifest.lock")
          else stop 1 ("manifest.lock is " ++ lockState)
      conditions <- W.get status "conditions" :: IO [String]
      rows <- W.get status "projects"
      let paths = map (K.lookup "path") rows
      ensure (null conditions && not (null rows) && length paths == Set.size (Set.fromList paths)) ("inconsistent workspace: " ++ show conditions)
      problems <- forM rows $ \row -> do
        xs <- W.get row "conditions" :: IO [String]
        p <- W.str row "path"
        ensure (isRelative p && all (\n -> notElem n ["..", ".", ".git", ".mess"]) (splitDirectories p)) "unsafe project path"
        let ok = all (\k -> maybe False (/= Null) (K.lookup k row)) ["head", "installed"] && all (\x -> elem x ["modified", "staged", "untracked", "on-branch", "head-changed"]) xs
        pure [p ++ " " ++ show xs | not ok]
      ensure (null (concat problems)) ("blocked projects: " ++ unwords (concat problems))
      pure (lockState, rows)
