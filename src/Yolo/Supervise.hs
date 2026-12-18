module Yolo.Supervise (execute, Outcome (..)) where

import Control.Concurrent
import Control.Exception
import Control.Monad
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Foreign.C
import GHC.Clock
import System.Directory
import System.Exit
import System.FilePath
import System.IO
import System.IO.Error
import System.Posix.Process (getAnyProcessStatus)
import System.Posix.Signals
import System.Posix.Types
import System.Process
import Text.Read (readMaybe)

-- Run only in the CLI while it owns all subprocesses. A subreaper adopts
-- orphaned descendants even when a helper creates another process group.
foreign import ccall unsafe "prctl" prctl :: CInt -> CULong -> CULong -> CULong -> CULong -> IO CInt

data Outcome = Exited ExitCode | TimedOut deriving (Eq, Show)

vanished :: IO a -> a -> IO a
vanished act fallback = catchIOError act (\e -> if isDoesNotExistError e then pure fallback else ioError e)
children :: IO [ProcessID]
children = do
  let tasks = "/proc/self/task"
  tids <- listDirectory tasks
  fmap concat $ forM tids $ \tid -> do
    b <- vanished (C.readFile (tasks </> tid </> "children")) B.empty
    mapM (maybe (fail "invalid child PID") pure . readMaybe . C.unpack) (C.words b)

-- Reap before reading the next generation. An unreaped child retains its PID.
drainChildren :: IO ()
drainChildren = do
  let reap = do
        result <- vanished (getAnyProcessStatus False False) Nothing
        when (maybe False (const True) result) reap
      loop 0 = fail "could not stop suite descendants"
      loop n = do
        reap
        pids <- children
        unless (null pids) $ do
          forM_ pids $ \pid -> vanished (signalProcess sigKILL pid) ()
          threadDelay 10000
          loop (n - 1)
  loop (200 :: Int)

pump :: Bool -> Handle -> Handle -> Handle -> IO ()
pump live from logHandle terminal = do
  bytes <- B.hGetSome from 32768
  unless (B.null bytes) $ do
    B.hPut logHandle bytes
    hFlush logHandle
    when live (B.hPut terminal bytes >> hFlush terminal)
    pump live from logHandle terminal

execute :: FilePath -> FilePath -> Bool -> Maybe Int -> String -> [String] -> IO Outcome
execute root logs live seconds exe args = do
  throwErrnoIfMinus1_ "subreaper" (prctl 36 1 0 0 0)
  let spec = (proc exe args){cwd = Just root, std_in = NoStream, std_out = CreatePipe, std_err = CreatePipe, create_group = True, close_fds = True}
  withBinaryFile (logs </> "stdout.log") WriteMode $ \out ->
    withBinaryFile (logs </> "stderr.log") WriteMode $ \err -> mask $ \restore -> do
      (_, Just a, Just b, ph) <- createProcess spec
      begin <- getMonotonicTimeNSec
      let worker h sink terminal = do
            done <- newEmptyMVar
            _ <- forkFinally (restore (pump live h sink terminal)) (putMVar done)
            pure done
      streams <- sequence [worker a out stdout, worker b err stderr]
      let inspect result = either throwIO pure result
          awaitStreams = mapM_ (\v -> readMVar v >>= inspect) streams
          finish = do
            result <- getProcessExitCode ph
            when (result == Nothing) $ do
              pid <- getPid ph
              forM_ pid $ \p -> vanished (signalProcessGroup sigTERM p) ()
              threadDelay 150000
              forM_ pid $ \p -> vanished (signalProcessGroup sigKILL p) ()
              void (waitForProcess ph)
            drainChildren
          wait = do
            forM_ streams $ \v -> tryReadMVar v >>= mapM_ inspect
            result <- getProcessExitCode ph
            now <- getMonotonicTimeNSec
            case result of
              Just code -> pure (Exited code)
              Nothing | maybe False (\s -> now - begin >= fromIntegral s * 1000000000) seconds -> pure TimedOut
              _ -> threadDelay 15000 >> wait
      (restore wait `finally` uninterruptibleMask_ finish) `finally` (awaitStreams `finally` (hClose a >> hClose b))
