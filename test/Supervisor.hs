module Supervisor where

import Control.Exception
import Control.Monad
import qualified Data.ByteString as B
import System.Directory
import System.Exit
import System.FilePath
import qualified Yolo.Runner as Runner
import Yolo.Storage
import Yolo.Supervise

tests :: IO ()
tests = do
  Left (ExitFailure 2) <- try (Runner.options ["--trust-plan"])
  Left (ExitFailure 2) <- try (Runner.options ["--trust-execution", "--suite", "boot", "--suite", "boot"])
  Left (ExitFailure 2) <- try (Runner.options ["--trust-execution", "--workspace", "x", "change"])
  Left (ExitFailure 2) <- try (Runner.options ["--trust-execution", "--timeout", "0"])
  root <- getTemporaryDirectory >>= canonicalizePath
  logs <- (root </>) <$> uuid
  bracket_ (createDirectory logs) (removePathForcibly logs) $ do
    let run = execute logs logs False
    Exited ExitSuccess <- run Nothing "printf" ["%s", "$(touch BAD)"]
    "$(touch BAD)" <- B.readFile (logs </> "stdout.log")
    False <- exists (logs </> "BAD")
    Exited (ExitFailure 7) <- run (Just 10) "sh" ["-c", "head -c 160000 /dev/zero >&2 & head -c 170000 /dev/zero; wait; exit 7"]
    forM_ [("stdout.log", 170000), ("stderr.log", 160000)] $ \(f, n) -> do
      size <- getFileSize (logs </> f)
      unless (size == n) (fail "truncated logs")
    TimedOut <- run (Just 1) "sh" ["-c", "sleep 30 & wait"]
    pure ()
