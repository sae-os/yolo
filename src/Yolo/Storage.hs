module Yolo.Storage where

import Control.Exception
import Control.Monad
import qualified Crypto.Hash.SHA256 as SHA
import Data.Bits
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.Char
import Data.IORef
import Data.List (intercalate, sort)
import qualified Data.Text as T
import qualified Data.Text.Encoding as E
import Foreign.C
import GHC.IO.Exception (IOErrorType (ResourceExhausted))
import System.Directory hiding (isSymbolicLink)
import System.Environment
import System.Exit
import System.FilePath
import System.IO
import System.IO.Error
import System.Posix.Files
import System.Posix.IO
import System.Posix.Types
import System.Posix.Unistd
import System.Posix.User
import Text.Printf

foreign import ccall unsafe "renameat2" renameNew :: CInt -> CString -> CInt -> CString -> CUInt -> IO CInt
foreign import ccall unsafe "flock" flock :: CInt -> CInt -> IO CInt

stop :: Int -> String -> IO a
stop n msg = hPutStrLn stderr msg >> exitWith (ExitFailure n)
ensure :: Bool -> String -> IO ()
ensure b msg = unless b (stop 3 msg)
hex :: B.ByteString -> String
hex = concatMap (printf "%02x") . B.unpack
sha :: B.ByteString -> String
sha = hex . SHA.hash

exists :: FilePath -> IO Bool
exists p = catchJust (\e -> if isDoesNotExistError e then Just () else Nothing) (True <$ getSymbolicLinkStatus p) (const (pure False))

type Identity = (Integer, Integer)
ident :: FileStatus -> Identity
ident st = (fromIntegral (deviceID st), fromIntegral (fileID st))
identity :: FilePath -> IO Identity
identity p = do
  st <- getSymbolicLinkStatus p
  actual <- canonicalizePath p
  ensure (isDirectory st && p == actual) ("unsafe directory: " ++ p)
  pure (ident st)
private :: FilePath -> IO Identity
private p = do
  i <- identity p
  st <- getSymbolicLinkStatus p
  uid <- getEffectiveUserID
  ensure (fileOwner st == uid && fileMode st .&. 0o7777 == 0o700) "expected private directory"
  pure i
matches :: IO Identity -> Identity -> IO ()
matches act expected = act >>= \actual -> ensure (actual == expected) "workspace identity changed"

registryPath :: IO FilePath
registryPath = do
  x <- lookupEnv "XDG_DATA_HOME"
  base <- case x of
    Just s | s /= "" -> pure s
    _ -> (</> ".local/share") <$> getHomeDirectory
  ensure (isAbsolute base) "relative XDG_DATA_HOME"
  pure (base </> "yolo")

registry :: IO FilePath
registry = do
  root <- registryPath
  createDirectoryIfMissing True root
  root <$ private root

validId :: String -> Bool
validId s = length s == 36 && s !! 14 == '4' && s !! 19 `elem` ("89ab" :: String) && and [if i `elem` [8, 13, 18, 23 :: Int] then c == '-' else isHexDigit c && not (isUpper c) | (i, c) <- zip [0 ..] s]
uuid :: IO String
uuid = do
  s <- take 36 <$> readFile "/proc/sys/kernel/random/uuid"
  unless (validId s) (stop 4 "UUID generation failed")
  pure s

flags :: OpenFileFlags
flags = defaultFileFlags{cloexec = True, nofollow = True, nonBlock = True}
dir :: FilePath -> (Fd -> IO a) -> IO a
dir p = bracket (openFd p ReadOnly flags{directory = True}) closeFd
syncDir :: FilePath -> IO ()
syncDir p = dir p fileSynchronise

atomic :: FilePath -> B.ByteString -> IO ()
atomic p raw = atomicWith p (\h -> B.hPut h raw) (pure ())

-- Inject failures without changing the process environment or filling a disk.
atomicWith :: FilePath -> (Handle -> IO ()) -> IO () -> IO ()
atomicWith p writeBody beforePublish = do
  let root = takeDirectory p
  bracketOnError (openBinaryTempFile root ".write") (\(q, h) -> hClose h >> removeFile q) $ \(q, h) -> do
    writeBody h
    hFlush h
    bracket (handleToFd h) closeFd fileSynchronise
    beforePublish
    renameFile q p
    syncDir root

regular :: FilePath -> (Fd -> IO ()) -> (Handle -> IO a) -> IO a
regular p check = bracket acquire hClose
 where
  acquire = bracketOnError (openFd p ReadOnly flags) closeFd $ \fd -> do
    st <- getFdStatus fd
    ensure (isRegularFile st) "expected regular file"
    check fd
    fdToHandle fd

inputLimit :: Int
inputLimit = 16777217

readBounded :: FilePath -> IO B.ByteString
readBounded p = regular p (const (pure ())) $ \h -> do
  b <- B.hGet h (inputLimit + 1)
  when (B.length b > inputLimit) (stop 2 "input too large")
  pure b

withLock :: Bool -> FilePath -> (IO () -> IO a) -> IO a
withLock mess p action = bracket (openFd p ReadWrite flags{creat = Just 0o600}) closeFd $ \fd -> do
  st <- getFdStatus fd
  uid <- getEffectiveUserID
  ensure (fileOwner st == uid && linkCount st == 1 && isRegularFile st) "unsafe operation lock"
  let check = do
        now <- getSymbolicLinkStatus p
        ensure (ident now == ident st && linkCount now == 1) "lock replaced"
  let acquire = if mess then setLock fd (WriteLock, AbsoluteSeek, 0, 0) else throwErrnoIfMinus1_ "flock" (flock (fromIntegral fd) 6)
  catchIOError acquire (\e -> if isPermissionError e || isAlreadyInUseError e || ioeGetErrorType e == ResourceExhausted then stop 5 "workspace busy" else ioError e)
  check
  action check

publish :: FilePath -> FilePath -> IO ()
publish a b = withCString a $ \src -> withCString b $ \dst -> do
  catchIOError (throwErrnoIfMinus1_ "renameat2" (renameNew (-100) src (-100) dst 1)) (\e -> if isAlreadyExistsError e then stop 3 "destination occupied" else ioError e)
  mapM_ (syncDir . takeDirectory) [a, b]

-- Match Stage 3's tuple and string representation for ordinary paths.
repr :: String -> String
repr s = q : concatMap esc s ++ [q]
 where
  q = if '\'' `elem` s && '"' `notElem` s then '"' else '\''
  esc c
    | c == q || c == '\\' = ['\\', c]
    | isPrint c = [c]
    | otherwise = show c

descriptor :: Fd -> FilePath
descriptor fd = "/proc/self/fd/" ++ show fd
mount :: Fd -> IO String
mount fd = do
  entries <- filter (C.isPrefixOf "mnt_id:") . C.lines <$> B.readFile ("/proc/self/fdinfo/" ++ show fd)
  case entries of
    [x] -> pure (C.unpack x)
    _ -> stop 3 "unknown mount"

-- Resolve each child relative to its pinned parent directory on Linux.
scan :: Bool -> FilePath -> Identity -> IO String
scan remove root expected = do
  matches (identity root) expected
  ctx <- newIORef SHA.init
  let feed b = modifyIORef' ctx (\c -> SHA.update c b)
      string = feed . E.encodeUtf8 . T.pack
      hashFile h c = do
        bytes <- B.hGetSome h 65536
        if B.null bytes then feed (SHA.finalize c) else hashFile h $! SHA.update c bytes
  dir (takeDirectory root) $ \parent -> do
    device <- mount parent
    let same fd = mount fd >>= \m -> ensure (device == m) "mount boundary"
        walk rel fd = do
          same fd
          let base = descriptor fd
          names <- sort <$> listDirectory base
          forM_ names $ \n -> do
            let p = base </> n
                parts = rel ++ [n]
                lock = parts == [".mess", "operation.lock"]
            st <- getSymbolicLinkStatus p
            ensure (n /= ".git" || isDirectory st) "external Git directory"
            ensure (take 1 (reverse rel) /= [".git"] || n `notElem` ["commondir", "worktrees", "gitdir"]) "linked worktree"
            string ("((" ++ intercalate ", " (map repr parts) ++ (if null rel then "," else "") ++ "), " ++ show (fileMode st) ++ ")")
            if isDirectory st
              then do
                dir p $ \child -> do
                  opened <- getFdStatus child
                  ensure (ident opened == ident st) "directory replaced"
                  walk parts child
                when remove (removeDirectory p)
              else do
                if lock
                  then ensure (isRegularFile st && linkCount st == 1 && fileSize st == 0) "unsafe MESS lock"
                  else
                    if isSymbolicLink st
                      then readSymbolicLink p >>= string . repr
                      else regular p same (\h -> unless remove (hashFile h SHA.init))
                when (remove && not lock) (removeFile p)
          when (remove && rel == [".mess"] && "operation.lock" `elem` names) (removeFile (base </> "operation.lock"))
    let child = descriptor parent </> takeFileName root
    dir child $ \fd -> matches (ident <$> getFdStatus fd) expected >> walk [] fd
    when remove $ do
      matches (ident <$> getSymbolicLinkStatus child) expected
      removeDirectory child
      fileSynchronise parent
  hex . SHA.finalize <$> readIORef ctx

lockBusy :: FilePath -> IO Bool
lockBusy p = bracket (openFd p ReadOnly flags) closeFd $ \fd -> do
  st <- getFdStatus fd
  ensure (isRegularFile st && linkCount st == 1) "invalid run lock"
  catchIOError (False <$ throwErrnoIfMinus1_ "flock" (flock (fromIntegral fd) 5)) (\e -> if ioeGetErrorType e == ResourceExhausted then pure True else ioError e)

withReader :: FilePath -> IO a -> IO a
withReader p action = bracket (openFd p ReadOnly flags{creat = Just 0o600}) closeFd $ \fd -> do
  st <- getFdStatus fd
  ensure (isRegularFile st && linkCount st == 1) "invalid operation lock"
  catchIOError (setLock fd (ReadLock, AbsoluteSeek, 0, 0)) (\_ -> stop 5 "workspace busy")
  action
