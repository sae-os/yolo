{-# LANGUAGE DeriveGeneric #-}

module Yolo.Workspace where

import Control.Monad
import Data.Aeson
import qualified Data.Aeson.Key as Key
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import Data.List (isPrefixOf, sort, sortOn)
import Data.Maybe
import qualified Data.Text as T
import qualified Data.Text.Encoding as E
import GHC.Generics (Generic)
import System.Directory
import System.Environment
import System.Exit
import System.FilePath
import System.IO
import System.Process
import Text.Read (readMaybe)
import Yolo.Plan hiding (digest)
import Yolo.Saved
import Yolo.Sexp (quote)
import Yolo.Storage

data Journal = Journal {schema :: Int, wid :: String, record, parent :: Identity, managed :: Bool, path :: FilePath, stage, tree :: Maybe Identity, imported :: Bool, distribution :: Object, plan_sha256, execution_sha256, snapshot, phase :: String, initial :: Maybe String, recovered :: Maybe Bool} deriving (Eq, Show, Generic)
journalOptions :: Options
journalOptions = defaultOptions{fieldLabelModifier = \n -> if n == "wid" then "id" else n, omitNothingFields = False}
instance FromJSON Journal where
  parseJSON = genericParseJSON journalOptions
instance ToJSON Journal where
  toJSON = genericToJSON journalOptions

get :: (FromJSON a) => Object -> Key -> IO a
get o k = case K.lookup k o of
  Just v | Success x <- fromJSON v -> pure x
  _ -> stop 3 ("missing or invalid " ++ Key.toString k)
str :: Object -> Key -> IO String
str = get

data Input = Input {raw :: B.ByteString, verified :: Plan, dist :: Object, projects :: [Object], locked :: K.KeyMap Object, suites :: [Object]}

decodeInput :: B.ByteString -> IO Input
decodeInput b = do
  p <- either (stop 2) pure (decodePlan b)
  Object o <- pure (document p)
  get o "reproducible" >>= flip ensure "preparation requires a reproducible plan"
  e <- get o "execution"
  Input b p <$> get e "distribution" <*> get e "projects" <*> get o "baseline" <*> get e "suites"

command :: FilePath -> String -> [String] -> IO B.ByteString
command root name args = do
  envs <- getEnvironment
  let keep k = not ("GIT_" `isPrefixOf` k) || k `elem` ["GIT_SSH", "GIT_SSH_COMMAND", "GIT_ASKPASS"]
      clean = [("GIT_NO_REPLACE_OBJECTS", "1"), ("GIT_NO_LAZY_FETCH", "1"), ("GIT_OPTIONAL_LOCKS", "0")] ++ filter (keep . fst) envs
      spec = (proc name args){cwd = Just root, env = Just clean, std_out = CreatePipe}
  withCreateProcess spec $ \_ out _ ph -> do
    Just h <- pure out
    let collect remaining chunks = do
          chunk <- B.hGetSome h (min 32768 (remaining + 1))
          when (B.length chunk > remaining) (stop 4 "command output too large")
          if B.null chunk
            then pure (B.concat (reverse chunks))
            else collect (remaining - B.length chunk) (chunk : chunks)
    b <- collect (32 * 1024 * 1024) []
    r <- waitForProcess ph
    case r of
      ExitSuccess -> pure b
      ExitFailure n -> stop (if name /= "git" && n >= 1 && n <= 5 then n else 4) (name ++ " failed: " ++ show (B.take 1024 b))

git :: FilePath -> [String] -> IO B.ByteString
git root args = command root "git" (["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"] ++ args)
mess :: FilePath -> [String] -> IO Object
mess root args = command root "mess" (args ++ ["--json"]) >>= either (stop 4) pure . eitherDecodeStrict'

overlay :: Input -> IO (Maybe B.ByteString)
overlay input = do
  rows <- forM (projects input) $ \p -> do
    i <- get p "id"
    old <- maybe (stop 3 "unknown project") pure (K.lookup (Key.fromText i) (locked input))
    url <- get p "remote"
    oid <- get p "commit"
    pure $ if all (\k -> K.lookup k old == K.lookup k p) ["remote", "commit"] then Nothing else Just ("(project " <> quote i <> " (remote " <> quote url <> ") (commit " <> quote oid <> "))")
  pure $ case catMaybes rows of
    [] -> Nothing
    xs -> Just (E.encodeUtf8 ("(overrides (format 1)\n" <> T.intercalate "\n" xs <> ")\n"))

repository :: FilePath -> Object -> IO ()
repository root expected = do
  void (identity root)
  void (identity (root </> ".git"))
  let check args s = git root args >>= \b -> ensure (b == E.encodeUtf8 (T.pack s) <> "\n") ("repository mismatch at " ++ root)
  check ["rev-parse", "--absolute-git-dir"] (root </> ".git")
  check ["config", "--get-all", "remote.origin.url"] =<< str expected "remote"
  check ["rev-parse", "HEAD"] =<< str expected "commit"
  check ["rev-parse", "--abbrev-ref", "HEAD"] "HEAD"

baseline :: FilePath -> Input -> IO ()
baseline root input = do
  repository root (dist input)
  void (identity (root </> ".mess"))
  changes <- git root ["status", "--porcelain=v1", "-uno"]
  ensure (B.null changes) "distribution changed"
  forM_ ["manifest.sexp", "manifest.lock"] $ \n -> do
    b <- readBounded (root </> n)
    original <- git root ["show", "HEAD:" ++ n]
    ensure (original == b) "changed distribution inputs"
  let file = root </> ".mess/overrides.sexp"
  present <- exists file
  actual <- if present then Just <$> readBounded file else pure Nothing
  expected <- overlay input
  ensure (actual == expected) "unexpected overrides"
  listing <- mess root ["list", "--locked"]
  rows <- get listing "projects"
  let rowsExpected = [old <> p | p <- projects input, Just (String i) <- [K.lookup "id" p], Just old <- [K.lookup (Key.fromText i) (locked input)]]
      field k v = K.lookup k listing == Just v
  ensure (field "schema" (Number 1) && field "locked" (Bool True) && field "success" (Bool True) && field "object_format" (String "sha1") && K.lookup "workspace" listing == K.lookup "workspace" (dist input) && sortOn (K.lookup "id") rows == rowsExpected) "distribution lock mismatch"

verify :: FilePath -> Input -> IO ()
verify root input = do
  baseline root input
  status <- mess root ["status", "--check"]
  rows <- get status "projects" :: IO [Object]
  let ids = map (K.lookup "id")
  ensure (K.lookup "synchronized" status == Just (Bool True) && sort (ids rows) == ids (projects input)) "incomplete checkout"
  forM_ (projects input) $ \p -> do
    name <- str p "path"
    repository (root </> name) p

save :: FilePath -> Journal -> String -> IO Journal
save r j state = do
  let next = j{phase = state}
      b = canonical (toJSON next)
  atomic (r </> "journal") (C.pack (sha b) <> "\n" <> b)
  pure next

load :: FilePath -> IO (Journal, Input)
load r = do
  current <- private r
  (checksum, b) <- C.break (== '\n') <$> readBounded (r </> "journal")
  ensure (not (B.null b) && C.pack (sha (B.tail b)) == checksum) "corrupt journal"
  j <- either (stop 3) pure (eitherDecodeStrict' (B.tail b))
  ensure (schema j == 1 && record j == current && wid j == takeFileName r && validId (wid j) && isAbsolute (path j) && managed j == (path j == r </> "tree")) "invalid workspace"
  matches (identity (takeDirectory (path j))) (parent j)
  bytes <- readBounded (r </> "plan.json")
  ensure (sha bytes == snapshot j) "plan changed"
  input <- decodeInput bytes
  ensure (dist input == distribution j && planHash (verified input) == plan_sha256 j && executionHash (verified input) == execution_sha256 j) "plan mismatch"
  pure (j, input)

checkDest :: FilePath -> IO ()
checkDest p = do
  root <- registry
  let walk q = do
        ensure (q /= root && takeFileName q `notElem` [".git", ".mess"]) "unsafe destination"
        forM_ [".git", ".mess"] $ \n -> exists (q </> n) >>= \b -> ensure (not b) "destination overlaps repository"
        unless (q == takeDirectory q) (walk (takeDirectory q))
  ensure (takeFileName p `notElem` ["", ".", "..", ".mess", ".git"]) "unsafe destination"
  void (identity (takeDirectory p))
  walk (takeDirectory p)
  exists p >>= \b -> ensure (not b) "destination occupied"

staging :: Journal -> FilePath
staging j = takeDirectory (path j) </> (".yolo-" ++ wid j)
checkStage :: Journal -> IO ()
checkStage j = do
  matches (identity (takeDirectory (path j))) (parent j)
  matches (private (staging j)) =<< needed (stage j)
needed :: Maybe Identity -> IO Identity
needed = maybe (stop 3 "unverified identity") pure
retire :: FilePath -> IO ()
retire r = forM_ ["journal", "plan.json", "overrides"] $ \n -> do
  let p = r </> n
  exists p >>= flip when (removeFile p >> syncDir r)

finish :: FilePath -> Journal -> IO Journal
finish r j = do
  matches (identity (path j)) =<< needed (tree j)
  exists (staging j) >>= flip when (checkStage j >> removeDirectory (staging j))
  result <- save r j (if managed j then "ready" else "handoff")
  unless (managed j) (retire r)
  pure result

materialize :: FilePath -> Journal -> Input -> Int -> IO Journal
materialize r j input jobs = do
  let s = staging j
      t = s </> "tree"
  checkStage j
  start <-
    if phase j /= "initializing"
      then pure j
      else do
        mapM_ (matches (identity t)) (tree j)
        present <- exists t
        if present
          then baseline t input
          else do
            url <- str (dist input) "remote"
            rev <- str (dist input) "commit"
            flagsOverride <- overlay input >>= maybe (pure []) (\b -> atomic (r </> "overrides") b >> pure ["--overrides", r </> "overrides"])
            void (command s "mess" (["init", "--commit", rev] ++ flagsOverride ++ [url, t]))
        identTree <- identity t
        known <- save r j{tree = Just identTree} "initializing"
        baseline t input
        save r known "syncing"
  expected <- needed (tree start)
  matches (identity t) expected
  done <-
    if phase start == "syncing"
      then do
        baseline t input
        void (mess t ["sync", "-j", show jobs])
        save r start "verifying"
      else pure start
  verify t input
  withLock True (t </> ".mess/operation.lock") $ \check -> do
    checkStage done
    names <- listDirectory s
    ensure (names == ["tree"]) "unexpected staging files"
    unless (managed done) (checkDest (path done))
    digest <- scan False t expected
    ensure (maybe True (== digest) (initial done)) "staging changed"
    ready <- save r done{initial = Just digest} "publishing"
    check
    matches (identity t) expected
    publish t (path done)
    finish r ready

advance :: FilePath -> Journal -> Input -> Int -> IO Journal
advance r j input jobs = do
  occupied <- exists (path j)
  if occupied
    then do
      ensure (phase j `elem` ["publishing", "handoff"]) "destination occupied or already published"
      finish r j
    else do
      ensure (phase j `elem` ["registered", "initializing", "syncing", "verifying", "publishing"]) "invalid phase"
      current <-
        if phase j /= "registered"
          then pure j
          else do
            createDirectory (staging j)
            syncDir (takeDirectory (path j))
            i <- private (staging j)
            save r j{stage = Just i} "initializing"
      materialize r current input jobs

prepare :: Input -> Bool -> Maybe FilePath -> Int -> IO Journal
prepare input trusted dst jobs = do
  root <- registry
  key <- uuid
  let r = root </> key
  p <- maybe (pure (r </> "tree")) (\d -> makeAbsolute d >>= \q -> q <$ checkDest q) dst
  createDirectory r
  syncDir root
  withLock False (r </> "lock") $ \check -> do
    i <- private r
    par <- identity (takeDirectory p)
    let plan = verified input
        j = Journal 1 key i par (isNothing dst) p Nothing Nothing trusted (dist input) (planHash plan) (executionHash plan) (sha (raw input)) "registered" Nothing Nothing
    atomic (r </> "plan.json") (raw input)
    void (save r j "registered")
    hPutStrLn stderr ("Preparing " ++ key)
    advance r j input jobs <* check

withRecord :: String -> (FilePath -> Journal -> Input -> IO a) -> IO a
withRecord key action = do
  unless (validId key) (stop 2 "invalid workspace ID")
  r <- (</> key) <$> registry
  exists (r </> "journal") >>= flip ensure "unknown workspace"
  void (private r)
  withLock False (r </> "lock") $ \check -> do
    (j, input) <- load r
    action r j input <* check

report :: Journal -> Object
report j = K.insert "ownership" (String (if phase j == "handoff" then "contributor" else if managed j then "managed" else "staging")) (K.filterWithKey (\k _ -> k `elem` ["schema", "id", "phase", "path", "distribution", "plan_sha256", "execution_sha256"]) fields)
 where
  fields = case toJSON j of Object o -> o; _ -> K.empty

cleanup :: FilePath -> Journal -> Bool -> Bool -> IO Object
cleanup r j dry force = do
  occupied <- exists (path j)
  staged <- exists (staging j)
  let published = managed j && occupied && phase j `elem` ["ready", "publishing", "cleaning"]
      target = if published then path j else staging j </> "tree"
      removed = report j{phase = "removed"}
  if phase j == "cleaning" && not (published || staged)
    then removed <$ unless dry (retire r)
    else do
      unless published $ do
        checkStage j
        names <- listDirectory (staging j)
        ensure (all (== "tree") names && target /= path j) "unexpected staging contents"
      present <- exists target
      let proceed changed remove = do
            when changed (hPutStrLn stderr "Checkout changed, recovered or incomplete. Local work may be lost.")
            if dry
              then pure (K.insert "dry_run" (Bool True) (K.insert "protected" (Bool changed) (report j)))
              else do
                ensure (not changed || force) "preserve changes or use --force"
                (now, _) <- load r
                ensure (j == now) "journal changed"
                unless published (checkStage j)
                void (save r j "cleaning")
                void remove
                unless published (removeDirectory (staging j))
                retire r
                pure (K.insert "protected" (Bool changed) removed)
      if not present
        then proceed False (pure ())
        else do
          expected <- needed (tree j)
          matches (identity target) expected
          void (identity (target </> ".mess"))
          withLock True (target </> ".mess/operation.lock") $ \check -> do
            hash <- scan False target expected
            proceed (Just hash /= initial j || recovered j == Just True) (check >> void (scan True target expected))

flag :: String -> [String] -> IO (Bool, [String])
flag k xs = do
  when (length (filter (== k) xs) > 1) (stop 2 ("duplicate " ++ k))
  pure (k `elem` xs, filter (/= k) xs)
option :: [String] -> [String] -> IO (Maybe String, [String])
option names = go Nothing []
 where
  go v acc [] = pure (v, reverse acc)
  go v acc (x : xs)
    | x `elem` names = case (v, xs) of
        (Nothing, y : ys) | not (null y || "-" `isPrefixOf` y) -> go (Just y) acc ys
        _ -> stop 2 ("missing or duplicate option " ++ x)
    | otherwise = go v (x : acc) xs
jobArgs :: [String] -> IO (Int, [String])
jobArgs xs = do
  (v, rest) <- option ["-j", "--jobs"] xs
  case readMaybe (fromMaybe "4" v) of
    Just n | n >= 1 && n <= 64 -> pure (n, rest)
    _ -> stop 2 "jobs must be 1..64"

planArgs :: [String] -> IO (Input, Bool)
planArgs args = do
  (saved, a) <- option ["--plan"] args
  (trust, rest) <- flag "--trust-plan" a
  bytes <- case saved of
    Just p | trust && null rest -> readBounded p
    Nothing | not trust && "--help" `notElem` rest -> do
      self <- getExecutablePath
      cwdNow <- getCurrentDirectory
      command cwdNow self (["plan", "--json", "--strict"] ++ rest)
    _ -> stop 2 "saved plans require --trust-plan and no selection options"
  input <- decodeInput bytes
  pure (input, trust)

emit :: Bool -> Object -> IO ()
emit machine o =
  if machine
    then C.putStrLn (canonical (Object o))
    else
      C.putStrLn (C.intercalate "  " [E.encodeUtf8 (Key.toText k) <> "=" <> canonical v | (k, v) <- K.toAscList o, k /= "schema"])

workspace :: String -> [String] -> IO ()
workspace cmd ["--help"] =
  putStrLn
    ( "Usage: yolo " ++ cmd ++ case cmd of
        "prepare" -> " [CHANGE ... | --plan FILE --trust-plan] [--dest DIR] [-j N] [--json]"
        "resume" -> " ID [-j N] [--json]"
        "clean" -> " ID [--dry-run] [--force] [--json]"
        _ -> " [--json]"
    )
workspace cmd args = do
  (jsonMode, a) <- flag "--json" args
  let bad = stop 2 "invalid workspace arguments"
  case cmd of
    "workspaces" | null a -> do
      root <- registry
      names <- filter validId . sort <$> listDirectory root
      active <- filterM (\n -> exists (root </> n </> "journal")) names
      rows <- mapM (fmap (report . fst) . load . (root </>)) active
      if jsonMode then C.putStrLn (canonical (object ["schema" .= (1 :: Int), "workspaces" .= rows])) else mapM_ (emit False) rows
    "prepare" -> do
      (jobs, b) <- jobArgs a
      (dst, c) <- option ["--dest"] b
      (input, trust) <- planArgs c
      prepare input trust dst jobs >>= emit jsonMode . report
    "resume" -> do
      (jobs, b) <- jobArgs a
      case b of
        [key] -> withRecord key (\r j input -> advance r j{recovered = Just True} input jobs >>= emit jsonMode . report)
        _ -> bad
    "clean" -> do
      (dry, b) <- flag "--dry-run" a
      (force, c) <- flag "--force" b
      case c of
        [key] -> withRecord key (\r j _ -> cleanup r j dry force >>= emit jsonMode)
        _ -> bad
    _ -> bad
