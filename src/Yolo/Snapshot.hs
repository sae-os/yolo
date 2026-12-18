module Yolo.Snapshot where

import Control.Exception (onException)
import Control.Monad
import Data.Aeson
import Data.Bits
import qualified Data.ByteString as B
import System.Directory hiding (isSymbolicLink)
import System.FilePath
import System.IO
import System.Posix.Files
import Yolo.Fingerprint
import Yolo.Plan (canonical)
import Yolo.Storage
import qualified Yolo.Workspace as W

-- Copy working bytes, never hardlinks. Recheck each leaf before opening it.
copySources :: FilePath -> FilePath -> [FilePath] -> IO ()
copySources source dest names = do
  ensure (not (under source dest)) "snapshot inside source tree"
  expected <- treeHash source names
  forM_ names $ \n -> do
    ensure (safe n) "unsafe snapshot name"
    let src = source </> n
        dst = dest </> n
    void (identity (takeDirectory src))
    createDirectoryIfMissing True (takeDirectory dst)
    void (identity (takeDirectory dst))
    st <- getSymbolicLinkStatus src
    if isDirectory st
      then createDirectoryIfMissing False dst
      else
        if isSymbolicLink st
          then do
            link <- readSymbolicLink src
            ensure (isRelative link && notElem ".." (splitDirectories link)) ("unsafe snapshot link: " ++ n)
            createSymbolicLink link dst
          else do
            ensure (isRegularFile st) "unsafe snapshot input"
            regular src (const (pure ())) $ \h -> withBinaryFile dst WriteMode $ \out -> do
              let loop = do
                    b <- B.hGetSome h 65536
                    unless (B.null b) (B.hPut out b >> loop)
              loop
            setFileMode dst (fileMode st .&. 0o777)
  actual <- treeHash dest names
  after <- treeHash source names
  ensure (expected == actual && expected == after) "source changed during snapshot"

location :: String -> IO FilePath
location rid = do
  unless (validId rid) (stop 2 "invalid run ID")
  base <- (</> "snapshots") <$> registry
  createDirectoryIfMissing False base
  void (private base)
  pure (base </> rid)

remember :: FilePath -> Identity -> Maybe String -> IO ()
remember folder i hash = do
  own <- private folder
  atomic (folder </> "owner.json") (canonical (object ["id" .= takeFileName folder, "folder" .= own, "tree" .= i, "hash" .= hash]))

withSnapshot :: String -> FilePath -> [FilePath] -> (FilePath -> IO ()) -> IO ()
withSnapshot rid root names action = do
  folder <- location rid
  createDirectory folder
  let target = folder </> "source"
  withLock False (folder </> "lock") $ \check -> do
    createDirectory target
    i <- private target
    remember folder i Nothing
    hPutStrLn stderr ("Snapshot " ++ rid ++ " at " ++ target)
    copySources root target names
    check
    action target

finalize :: FilePath -> Bool -> IO ()
finalize target success = do
  let folder = takeDirectory target
  owner <- readBounded (folder </> "owner.json") >>= either (stop 3) pure . eitherDecodeStrict'
  i <- W.get owner "tree"
  matches (private folder) =<< W.get owner "folder"
  matches (private target) i
  hash <- scan False target i
  remember folder i (Just hash)
  when success (discard target i hash >> removeFile (folder </> "owner.json"))

-- Detach the public path before the final comparison. A concurrent new
-- occupant of source is never part of the deletion walk.
discard :: FilePath -> Identity -> String -> IO ()
discard target i expected = do
  let staging = takeDirectory target </> "deleting"
  matches (private target) i
  when (target /= staging) (publish target staging)
  let verify = do
        matches (private staging) i
        actual <- scan False staging i
        ensure (actual == expected) "snapshot changed during cleanup"
      restore = when (target /= staging) (publish staging target)
  verify `onException` restore
  void (scan True staging i)

clean :: [String] -> IO ()
clean args = do
  (force, a) <- W.flag "--force" args
  (dry, b) <- W.flag "--dry-run" a
  rid <- case b of [x] -> pure x; _ -> stop 2 "usage: yolo clean --snapshot RUN_ID [--dry-run] [--force]"
  folder <- location rid
  void (private folder)
  withLock False (folder </> "lock") $ \check -> do
    owner <- readBounded (folder </> "owner.json") >>= either (stop 3) pure . eitherDecodeStrict'
    stored <- W.str owner "id"
    ensure (stored == rid) "invalid snapshot ID"
    matches (private folder) =<< W.get owner "folder"
    i <- W.get owner "tree"
    pending <- exists (folder </> "deleting")
    let target = folder </> (if pending then "deleting" else "source")
    matches (private target) i
    hash <- scan False target i
    previous <- W.get owner "hash"
    let changed = previous /= Just hash
    putStrLn (target ++ if changed then " (changed or incomplete)" else " (unchanged)")
    unless dry $ do
      ensure (force || not changed) "snapshot changed, preserve edits or use --force"
      check
      discard target i hash
      removeFile (folder </> "owner.json")
