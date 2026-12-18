module Main (main) where

import Data.Version (showVersion)
import Paths_yolo (version)
import System.Environment (getArgs)
import System.IO (hSetEncoding, stderr, stdout, utf8)
import System.IO.Error (catchIOError)
import System.Posix.Files (setFileCreationMask)
import Yolo.CLI (run)
import Yolo.Runner (historyCommand, preview, runCommand)
import qualified Yolo.Snapshot as Snapshot
import Yolo.Storage (stop)
import Yolo.Workspace (workspace)

main :: IO ()
main = do
  mapM_ (\h -> hSetEncoding h utf8) [stdout, stderr]
  _ <- setFileCreationMask 0o077
  args <- getArgs
  let dispatch = case args of
        cmd : rest | elem cmd ["runs", "report", "logs"] -> historyCommand cmd rest
        "plan" : rest | elem "--local" rest -> preview rest
        "clean" : rest | elem "--snapshot" rest -> Snapshot.clean (filter (/= "--snapshot") rest)
        "run" : rest -> runCommand rest
        cmd : rest | cmd `elem` ["prepare", "resume", "workspaces", "clean"] -> workspace cmd rest
        _ -> run (showVersion version) args
  catchIOError dispatch (stop 4 . show)
