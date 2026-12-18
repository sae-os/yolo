module Yolo.Fingerprint where

import Control.Monad
import qualified Crypto.Hash.SHA256 as SHA
import Data.Aeson
import Data.Bits
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.List (isPrefixOf, sort)
import qualified Data.Set as S
import qualified Data.Text as T
import qualified Data.Text.Encoding as E
import System.Directory hiding (isSymbolicLink)
import System.FilePath
import System.Posix.Files
import Yolo.Config
import Yolo.Local
import Yolo.Plan (canonical)
import Yolo.Storage
import qualified Yolo.Validate as V
import qualified Yolo.Workspace as W

data View = View {fingerprint :: Maybe String, files :: [FilePath], details :: Value} deriving (Show)

under :: FilePath -> FilePath -> Bool
under a b = splitDirectories a `isPrefixOf` splitDirectories b

safe :: FilePath -> Bool
safe p = isRelative p && all (\x -> notElem (T.toLower (T.pack x)) ["", ".git", ".mess", ".", ".."]) (splitDirectories p)

fileHash :: FilePath -> IO String
fileHash p = regular p (const (pure ())) $ \h -> do
  let loop c = do
        bytes <- B.hGetSome h 65536
        if B.null bytes then pure (hex (SHA.finalize c)) else loop $! SHA.update c bytes
  loop SHA.init

-- Never traverse symlink ancestors. Leaf links are represented by their target.
inspectFile :: FilePath -> FilePath -> IO Value
inspectFile root rel = do
  let p = root </> rel
  void (identity (takeDirectory p))
  st <- getSymbolicLinkStatus p
  value <-
    if isSymbolicLink st
      then do
        link <- readSymbolicLink p
        resolved <- canonicalizePath p
        ensure (isRelative link && under root resolved && safe (makeRelative root resolved)) ("escaping link: " ++ rel)
        pure (sha (E.encodeUtf8 (T.pack link)))
      else
        if isDirectory st
          then pure "directory"
          else do
            ensure (isRegularFile st) ("special file: " ++ rel)
            fileHash p
  pure (toJSON (rel, fromIntegral (fileMode st .&. (if isDirectory st then 0o170000 else 0o170777)) :: Int, value))

treeHash :: FilePath -> [FilePath] -> IO String
treeHash root names = sha . canonical . toJSON <$> mapM (inspectFile root) names

explicit :: FilePath -> (FilePath -> Bool) -> FilePath -> IO [FilePath]
explicit root skip rel
  | skip rel = pure []
  | otherwise = do
      let p = root </> rel
      void (identity (takeDirectory p))
      st <- getSymbolicLinkStatus p
      if isDirectory st
        then do
          names <- sort <$> listDirectory p
          rest <- concat <$> mapM (explicit root skip . (rel </>)) names
          pure (rel : rest)
        else pure [rel]

utf :: B.ByteString -> IO String
utf b = either (const (stop 3 "non UTF-8 Git path")) (pure . T.unpack) (E.decodeUtf8' b)

repoView :: FilePath -> [FilePath] -> (FilePath -> Bool) -> FilePath -> IO (Value, [FilePath], [FilePath])
repoView root repos skip prefix = do
  let dirPath = root </> prefix
      git args = W.git dirPath (["-c", "core.untrackedCache=false"] ++ args)
      names args = git ("ls-files" : "-z" : args) >>= mapM utf . filter (not . B.null) . C.split '\0'
      owns p = not (skip p || any (\sub -> sub /= prefix && sub /= "" && (null prefix || under prefix sub) && under sub p) repos)
      resolve n = if null prefix then n else prefix </> n
  void (identity (dropTrailingPathSeparator dirPath))
  headInfo <- git ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=no", "--no-renames"]
  let fields = C.split '\0' headInfo
      header name = map (C.drop (C.length name)) (filter (C.isPrefixOf name) fields)
  ensure (not (any (C.isPrefixOf "u ") fields)) "unresolved Git conflict"
  branch <- mapM utf (header "# branch.head ")
  oid <- mapM utf (header "# branch.oid ")
  tracked <- names ["--stage"]
  changes <- names ["--modified", "--others", "--exclude-standard"]
  let split n = let (info, p) = break (== '\t') n in (resolve (drop 1 p), info)
      entries = filter (owns . fst) (map split tracked)
      changed = filter owns (map resolve changes)
  ensure (all (\(_, v) -> not ("160000 " `isPrefixOf` v)) entries) "unmanaged submodule"
  let evidence = object ["path" .= prefix, "head" .= oid, "branch" .= branch, "index_sha256" .= sha (canonical (toJSON entries)), "changed_paths" .= sort changed]
  pure (evidence, map fst entries ++ changed, changed)

observe :: Bool -> Source -> Bool -> IO View
observe snapshot src unlocked = do
  (lockState, rows) <- inventory src unlocked
  let root = rootPath src
      Inputs inc exc = V.configInputs (config src)
      skip p = not (safe p) || any (\x -> under x p) exc
      cfg = takeFileName (configPath src)
  paths <- mapM (flip W.str "path") rows
  let repos = if mode src == Plain then [] else "" : sort paths
  observations <- mapM (repoView root repos skip) repos
  extras <- concat <$> mapM (explicit root skip) inc
  let allPaths = S.toAscList (S.fromList (cfg : extras ++ concat [xs | (_, xs, _) <- observations]))
      dirty = S.fromList (cfg : extras ++ concat [xs | (_, _, xs) <- observations])
  current <- filterM (exists . (root </>)) allPaths
  forM_ current $ \p -> do
    void (identity (takeDirectory (root </> p)))
    st <- getSymbolicLinkStatus (root </> p)
    when (isSymbolicLink st) $ do
      void (inspectFile root p)
      when snapshot $ do
        link <- readSymbolicLink (root </> p)
        ensure (notElem ".." (splitDirectories link)) ("unsafe snapshot link: " ++ p)
  let hashed = filter (flip S.member dirty) current
  digest <- treeHash root hashed
  let meta = object ["kind" .= show (mode src), "lockfile" .= lockState, "projects" .= rows, "repositories" .= [o | (o, _, _) <- observations], "include" .= inc, "exclude" .= exc, "content_sha256" .= digest, "missing" .= S.toAscList (S.difference (S.fromList allPaths) (S.fromList current))]
      result = if null inc && mode src == Plain then Nothing else Just (sha (canonical meta))
  pure (View result current meta)
