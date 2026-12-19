module Supervisor where

import Control.Concurrent
import Control.Exception
import Control.Monad
import qualified Data.Aeson as A
import qualified Data.Aeson.KeyMap
import qualified Data.ByteString as B
import System.Directory
import System.Environment
import System.Exit
import System.FilePath
import System.Posix.Files (setFileMode)
import qualified Yolo.Runner as Runner
import Yolo.Storage
import Yolo.Supervise
import qualified Yolo.Workspace as W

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
    -- Cancellation must stop the suite even while both pipes are open.
    done <- newEmptyMVar
    worker <- forkFinally (run Nothing "sh" ["-c", "echo started > ready; sleep 30 & wait"]) (putMVar done)
    let waitReady 0 = fail "suite failed to start"
        waitReady n = exists (logs </> "ready") >>= flip unless (threadDelay 10000 >> waitReady (n - 1))
    waitReady (500 :: Int)
    throwTo worker UserInterrupt
    Left interrupted <- takeMVar done
    unless (fromException interrupted == Just UserInterrupt) (fail "lost cancellation")
    old <- lookupEnv "XDG_DATA_HOME"
    bracket_ (setEnv "XDG_DATA_HOME" logs) (maybe (unsetEnv "XDG_DATA_HOME") (setEnv "XDG_DATA_HOME") old) $ do
      let storeRoot = logs </> "yolo"
      createDirectory storeRoot
      setFileMode storeRoot 0o700
      let runs = storeRoot </> "runs"
      createDirectory runs
      setFileMode runs 0o700
      rid <- uuid
      let folder = runs </> rid
          reportFile = folder </> "report.json"
          checkState expected = do
            result <- Runner.loadReport rid
            state <- W.str result "status"
            unless (state == expected) (fail state)
      createDirectory folder
      setFileMode folder 0o700
      let doc = A.object ["schema" A..= (1 :: Int), "id" A..= rid, "status" A..= A.String "running", "suites" A..= ([] :: [A.Value])]
      atomic reportFile (B.toStrict (A.encode doc))
      withLock False (folder </> "lock") $ \_ -> checkState "running"
      checkState "interrupted"
      A.Object fields <- pure doc
      (_, small) <- Runner.encodeReport 256 (Data.Aeson.KeyMap.insert "inventory" (A.toJSON (replicate 512 'i')) fields)
      atomic reportFile small
      True <- Runner.loadReport rid >>= flip W.get "inventory_omitted"
      atomic reportFile "{"
      Left (ExitFailure 3) <- try (Runner.loadReport rid)
      pure ()
