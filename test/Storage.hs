{-# LANGUAGE ScopedTypeVariables #-}

module Storage where

import Control.Exception
import Control.Monad
import qualified Data.List
import qualified Data.Set
import System.Directory
import System.Exit
import System.FilePath
import qualified System.IO
import System.Posix.Files
import qualified Yolo.Fingerprint as F
import qualified Yolo.Local as Local
import qualified Yolo.Snapshot as Snapshot
import Yolo.Storage
import qualified Yolo.Workspace as W

tests :: IO ()
tests = do
  root <- getTemporaryDirectory >>= canonicalizePath
  key <- uuid
  (jobs, rest) <- W.jobArgs ["-j", "8", "test"]
  unless (jobs == 8 && rest == ["test"]) (fail "jobs")
  Left (ExitFailure 2) <- try (W.planArgs ["--plan", "absent"])
  Left (ExitFailure 2) <- try (W.planArgs ["--plan", "absent", "--trust-plan", "x"])
  let base = root </> key
      a = base </> "a"
      b = base </> "b"
  bracket_ (createDirectory base) (removePathForcibly base) $ do
    createDirectory a
    writeFile (base </> "yolo.sexp") "(yolo (format 1)(suite \"root\" (command \"true\")))"
    withCurrentDirectory a $ do
      src <- Local.discover Nothing
      unless (Local.rootPath src == base && Local.mode src == Local.Plain) (fail "parent discovery")
      writeFile "yolo.sexp" "(yolo (format 1)(suite \"child\" (command \"true\")))"
      child <- Local.discover Nothing
      unless (Local.rootPath child == a) (fail "nearest config")
    createDirectory b
    Left (ExitFailure 3) <- try (publish a b)
    removeDirectory b
    publish a b
    i <- identity b
    atomic (base </> "outside") "keep"
    createSymbolicLink (base </> "outside") (b </> "link")
    before <- scan False b i
    atomic (b </> "ignored") "edits"
    after <- scan False b i
    unless (before /= after) (fail "ignored file missing")
    void (scan True b i)
    "keep" <- readBounded (base </> "outside")
    withLock False (base </> "lock") $ \check -> do
      Left (ExitFailure 5) <- try (withLock False (base </> "lock") id)
      check
    let cfg = base </> "yolo.sexp"
        measure = Local.discover (Just cfg) >>= flip (F.observe False) False
    Nothing <- F.fingerprint <$> measure
    writeFile cfg "(yolo (format 1)(inputs (include \"code\")(exclude \"code/cache\"))(suite \"test\" (command \"true\")))"
    createDirectory (base </> "code")
    let change = writeFile (base </> "code/file")
    change "one"
    let copyRoot = base </> "copy"
    createDirectory copyRoot
    expectedCopy <- F.treeHash (base </> "code") ["file"]
    Snapshot.copySources (base </> "code") copyRoot ["file"] expectedCopy
    change "other"
    Left (ExitFailure 3) <- try (Snapshot.copySources (base </> "code") copyRoot ["file"] expectedCopy)
    change "one"
    writeFile (copyRoot </> "file") "snapshot"
    "one" <- readFile (base </> "code/file")
    Just x <- F.fingerprint <$> measure
    writeFile (base </> "code/cache") "ignored"
    Just y <- F.fingerprint <$> measure
    change "two"
    Just z <- F.fingerprint <$> measure
    unless (x == y && y /= z) (fail "local input hash")
    createSymbolicLink "../yolo.sexp" (base </> "code/link")
    void measure
    source <- Local.discover (Just cfg)
    Left (ExitFailure 3) <- try (F.observe True source False)
    createSymbolicLink "/tmp" (base </> "code/escape")
    Left (ExitFailure 3) <- try measure
    pure ()
    let target = base </> "state"
        abort = ioError (userError "injected storage failure")
        partial h = System.IO.hPutStr h "partial"
    atomic target "original"
    forM_ [atomicWith target (\h -> partial h >> abort) (pure ()), atomicWith target partial abort] $ \action -> do
      Left (_ :: IOException) <- try action
      "original" <- readBounded target
      leftovers <- filter (Data.List.isPrefixOf ".write") <$> listDirectory base
      unless (null leftovers) (fail "incomplete atomic write")
    let retained = base </> "retained"
    createDirectory retained
    setFileMode retained 0o700
    inode <- private retained
    oldHash <- scan False retained inode
    writeFile (retained </> "late") "preserve"
    Left (ExitFailure 3) <- try (Snapshot.discard retained inode oldHash)
    "preserve" <- readBounded (retained </> "late")
    renameDirectory retained (base </> "moved")
    createDirectory retained
    setFileMode retained 0o700
    Left (ExitFailure 3) <- try (Snapshot.discard retained inode oldHash)
    True <- doesDirectoryExist retained
    pure ()
    let owns = F.ownedBy (Data.Set.fromList ["", "src", "src/lib"])
    unless (owns "" "src2" && owns "src" "src/libc/file" && not (owns "src" "src/lib/file") && not (owns "" "src/")) (fail "nested ownership")
    let ids = [0 .. 10] :: [Int]
    order <- F.inspectRepos pure ids
    unless (order == ids) (fail "inspection order")
    Left (ExitFailure 3) <- try (F.inspectRepos (\n -> if n == 2 then exitWith (ExitFailure 3) else pure n) ids)
    pure ()
