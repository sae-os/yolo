{-# LANGUAGE ScopedTypeVariables #-}

module Yolo.Runner where

import Control.Concurrent (myThreadId)
import Control.Exception
import Control.Monad
import Data.Aeson hiding (Result)
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as C
import Data.Foldable (toList)
import Data.List (nub, sortOn)
import Data.Maybe
import qualified Data.Text as T
import qualified Data.Text.Encoding as E
import Data.Time.Clock
import GHC.Clock
import System.Directory
import System.Exit
import System.FilePath
import System.IO
import System.Posix.Signals
import Text.Read (readMaybe)
import qualified Yolo.Baseline as Base
import qualified Yolo.Fingerprint as F
import qualified Yolo.Local as L
import Yolo.Plan (canonical)
import qualified Yolo.Snapshot as Snapshot
import Yolo.Storage
import Yolo.Supervise
import qualified Yolo.Validate as V
import Yolo.Workspace hiding (finish)

data Policy = Policy {machine, quiet, keepGoing :: Bool, deadline :: Maybe Int, requested :: [String]} deriving (Show)

options :: [String] -> IO (Policy, Maybe String, [String])
options args = do
  (trust, a) <- flag "--trust-execution" args
  unless trust (stop 2 "running host commands requires --trust-execution")
  (jsonMode, b) <- flag "--json" a
  (silent, c) <- flag "--quiet" b
  (keep, d) <- flag "--keep-going" c
  (seconds, e) <- option ["--timeout"] d
  limit <- forM seconds $ \v -> case readMaybe v of
    Just n | n > 0 && n <= 2147483647 -> pure n
    _ -> stop 2 "expected positive timeout in seconds"
  (key, f) <- option ["--workspace"] e
  let collect names rest [] = pure (reverse names, reverse rest)
      collect names rest ("--suite" : n : xs) | Base.validId (T.pack n) = collect (n : names) rest xs
      collect _ _ ("--suite" : _) = stop 2 "expected suite name"
      collect names rest (v : vs) = collect names (v : rest) vs
  (names, rest) <- collect [] [] f
  when (nub names /= names || isJust key && not (null rest)) (stop 2 "duplicate suite or incompatible workspace options")
  pure (Policy jsonMode silent keep limit names, key, rest)

selectSuites :: Policy -> Input -> IO [Object]
selectSuites opts input = choose opts (suites input)

choose :: Policy -> [Object] -> IO [Object]
choose opts available = do
  names <- mapM (flip str "name") available
  let selected = requested opts
  forM_ selected $ \n -> unless (n `elem` names) (stop 2 ("unknown suite: " ++ n))
  pure [s | (n, s) <- zip names available, null selected || n `elem` selected]

history :: IO FilePath
history = do
  root <- (</> "runs") <$> registry
  createDirectoryIfMissing False root
  root <$ private root

summary :: Object -> IO ()
summary o = do
  rid <- str o "id"
  key <- str o "workspace"
  state <- str o "status"
  modified <- get o "modified"
  putStrLn (rid ++ "  " ++ state ++ "  workspace " ++ key ++ if modified then " (modified)" else "")

display :: Bool -> Object -> IO ()
display True o = C.putStrLn (canonical (Object o))
display False o = do
  forM_ [("inputs_changed", "Source"), ("snapshot_changed", "Snapshot")] $ \(k, n) ->
    forM_ (K.lookup k o) $ \v ->
      putStrLn
        ( n ++ case v of
            Bool True -> " inputs changed"
            Bool False -> " inputs unchanged"
            _ -> " comparison unavailable"
        )
  summary o
  rows <- get o "suites" :: IO [Object]
  forM_ rows $ \row -> do
    n <- str row "name"
    state <- str row "status"
    ms <- get row "duration_ms" :: IO Integer
    putStrLn (n ++ "  " ++ state ++ "  " ++ show ms ++ " ms")

data Result = Result String (Maybe Int) (Maybe Int) (Maybe String)
rowFor :: String -> Integer -> Result -> Value
rowFor name ms (Result state code signal msg) = object ["name" .= name, "status" .= state, "duration_ms" .= ms, "exit_code" .= code, "signal" .= signal, "error" .= msg]

-- One journal per invocation. Completed rows survive even if a later suite fails.
data RunContext = RunContext {workDir :: FilePath, label :: String, info :: Object, completed :: String -> IO Object}

-- Never publish a record that history cannot reopen.
encodeReport :: Int -> Object -> IO (Value, C.ByteString)
encodeReport limit fields = do
  let full = Object fields
      fullBytes = canonical full
  if C.length fullBytes <= limit
    then pure (full, fullBytes)
    else do
      let compact = Object (K.insert "inventory_omitted" (Bool True) (K.delete "inventory" fields))
          bytes = canonical compact
      when (C.length bytes > limit) (stop 4 "report exceeds history size limit")
      pure (compact, bytes)

runSuites :: Policy -> String -> RunContext -> Bool -> [Object] -> IO ()
runSuites opts rid context modified selected = do
  root <- history
  let folder = root </> rid
  createDirectory folder
  createDirectory (folder </> "suites")
  syncDir root
  started <- getCurrentTime
  begin <- getMonotonicTimeNSec
  let elapsed start = do
        now <- getMonotonicTimeNSec
        pure (fromIntegral ((now - start) `div` 1000000) :: Integer)
      persist state rows = do
        ms <- elapsed begin
        extra <- if state == "running" then pure K.empty else completed context state
        Object common <- pure $ object ["schema" .= (1 :: Int), "id" .= rid, "workspace" .= label context, "started" .= started, "duration_ms" .= ms, "modified" .= modified, "timeout_seconds" .= deadline opts, "keep_going" .= keepGoing opts, "status" .= (state :: String), "suites" .= (rows :: [Value])]
        (doc, bytes) <- encodeReport inputLimit (extra <> info context <> common)
        atomic (folder </> "report.json") bytes
        pure doc
      finish state rows = do
        Object reportObj <- persist state rows
        display (machine opts) reportObj
        case state of
          "passed" -> pure ()
          "cancelled" -> exitWith (ExitFailure 130)
          "error" -> exitWith (ExitFailure 4)
          _ -> exitWith (ExitFailure 1)
      placeholder state suite = do
        name <- str suite "name"
        pure (rowFor name 0 (Result state Nothing Nothing Nothing))
      announce msg = unless (machine opts || quiet opts) (hPutStrLn stderr msg)
      loop failed done [] = finish (if failed then "failed" else "passed") done
      loop failed done (suite : rest) = do
        name <- str suite "name"
        exe <- str suite "executable"
        args <- get suite "arguments"
        let logs = folder </> "suites" </> name
        createDirectory logs
        running <- placeholder "running" suite
        pending <- mapM (placeholder "pending") rest
        void (persist "running" (done ++ running : pending))
        announce ("Running " ++ name)
        start <- getMonotonicTimeNSec
        result <-
          catches
            (convert <$> execute (workDir context) logs (not (quiet opts || machine opts)) (deadline opts) exe args)
            [ Handler (\(e :: IOException) -> pure (Result "error" Nothing Nothing (Just (displayException e))))
            , Handler (\e -> case e of UserInterrupt -> pure (Result "cancelled" Nothing Nothing Nothing); _ -> throwIO e)
            ]
        ms <- elapsed start
        let Result state _ _ msg = result
            rows = done ++ [rowFor name ms result]
            abort status = mapM (placeholder "skipped") rest >>= finish status . (rows ++)
        mapM_ (hPutStrLn stderr) msg
        announce (name ++ "  " ++ state)
        case state of
          "passed" -> loop failed rows rest
          "error" -> abort state
          "cancelled" -> abort state
          _ | keepGoing opts -> loop True rows rest
          _ -> abort "failed"
      convert TimedOut = Result "timeout" Nothing Nothing Nothing
      convert (Exited ExitSuccess) = Result "passed" (Just 0) Nothing Nothing
      convert (Exited (ExitFailure n))
        | n < 0 = Result "failed" Nothing (Just (-n)) Nothing
        | otherwise = Result "failed" (Just n) Nothing Nothing
  thread <- myThreadId
  let install = installHandler sigTERM (CatchOnce (throwTo thread UserInterrupt)) Nothing
  withLock False (folder </> "lock") $ \_ -> bracket install (\old -> installHandler sigTERM old Nothing) $ \_ -> do
    announce ("Run " ++ rid ++ " in workspace " ++ label context)
    loop False [] selected

-- Check the MESS ownership records before taking the exclusive operation lock.
-- Local edits may differ from the pins, but missing or exchanged clones cannot run.
executeManaged :: Policy -> String -> IO ()
executeManaged opts key = withRecord key $ \_ j input -> do
  ensure (managed j && phase j == "ready") "expected a ready managed workspace"
  selected <- selectSuites opts input
  let root = path j
  expected <- needed (tree j)
  matches (identity root) expected
  void (identity (root </> ".mess"))
  status <- mess root ["status"]
  rows <- get status "projects" :: IO [Object]
  let ids = map (K.lookup "id")
  ensure (sortOn id (ids rows) == ids (projects input) && K.lookup "conditions" status == Just (toJSON ([] :: [String]))) "unexpected projects or pending operation"
  forM_ rows $ \row -> do
    conditions <- get row "conditions" :: IO [String]
    ensure (all (`elem` ["modified", "staged", "unstaged", "untracked", "head-changed", "on-branch", "ignored"]) conditions && all (\k -> maybe False (/= Null) (K.lookup k row)) ["head", "installed", "locked"]) "invalid project ownership or state"
  withLock True (root </> ".mess/operation.lock") $ \check -> do
    forM_ ((root, dist input) : [(root </> T.unpack p, s) | s <- projects input, Just (String p) <- [K.lookup "path" s]]) $ \(repo, obj) -> do
      void (identity repo)
      void (identity (repo </> ".git"))
      origin <- str obj "remote"
      actual <- git repo ["config", "--get-all", "remote.origin.url"]
      ensure (actual == E.encodeUtf8 (T.pack origin) <> "\n") "unexpected repository origin"
    fingerprint <- scan False root expected
    let modified = Just fingerprint /= initial j
    when modified (hPutStrLn stderr "warning: workspace differs from prepared checkout")
    check
    rid <- uuid
    let meta = K.fromList [("plan_sha256", toJSON (plan_sha256 j)), ("execution_sha256", toJSON (execution_sha256 j))]
    runSuites opts rid (RunContext root key meta (const (pure K.empty))) modified selected

runCommand :: [String] -> IO ()
runCommand ["--help"] = putStrLn "Usage: yolo run --trust-execution [--config FILE [--snapshot] | --fresh [CHANGE ...] | --plan FILE --trust-plan | --workspace ID] [--allow-unlocked] [--suite NAME]... [--timeout SECONDS] [--keep-going] [--quiet] [--json]"
runCommand args = do
  (opts, key, rest) <- options args
  (fresh, remaining) <- flag "--fresh" rest
  let saved = elem "--plan" remaining
  when (fresh && saved) (stop 2 "choose --fresh or --plan")
  case key of
    Just k -> executeManaged opts k
    Nothing | fresh || saved -> do
      (jobs, more) <- jobArgs remaining
      (input, trust) <- planArgs more
      void (selectSuites opts input)
      j <- prepare input trust Nothing jobs
      executeManaged opts (wid j)
    Nothing -> runLocal opts remaining

-- Secondary inspection failures must not replace the suite outcome.
inspectResult :: IO a -> IO (Maybe a)
inspectResult action =
  (Just <$> action)
    `catches` [Handler (\(e :: IOException) -> warn (displayException e)), Handler (\(e :: ExitCode) -> warn (show e))]
 where
  warn reason = hPutStrLn stderr ("warning: post-run inspection failed: " ++ reason) >> pure Nothing

checkLocation :: FilePath -> IO ()
checkLocation root = do
  reg <- registryPath >>= canonicalizePath
  ensure (not (F.under root reg)) "set XDG_DATA_HOME outside the source tree"

runLocal :: Policy -> [String] -> IO ()
runLocal opts args = do
  (src, unlocked, copy) <- localArgs args
  let root = L.rootPath src
  selected <- localSelection opts src
  checkLocation root
  L.withLocalLock False src $ do
    before <- F.observe copy src unlocked
    when (copy && isNothing (F.fingerprint before)) (stop 2 "plain snapshots require declared inputs")
    rid <- uuid
    let meta = K.fromList [("local", Bool True), ("reproducible", Bool False), ("snapshot", Bool copy), ("inventory", F.details before), ("source_sha256", toJSON (F.fingerprint before)), ("commands", toJSON selected)]
        perform target = do
          checked <- L.discover (Just (L.configPath src))
          ensure (L.config checked == L.config src && L.mode checked == L.mode src) "configuration changed"
          when copy $ do
            captured <- F.observe copy src unlocked
            ensure (F.fingerprint captured == F.fingerprint before && F.files captured == F.files before) "source changed during capture"
          initialCopy <- if copy then Just <$> identity target else pure Nothing
          let measure = traverse (scan False target) initialCopy
          start <- measure
          let compareInputs state = do
                after <- join <$> inspectResult (F.fingerprint <$> F.observe copy src unlocked)
                end <- join <$> inspectResult measure
                pure $
                  K.fromList $
                    [("inputs_changed", toJSON ((/=) <$> F.fingerprint before <*> after)), ("source_after_sha256", toJSON after)]
                      ++ [("snapshot_changed", toJSON ((/=) <$> start <*> end)) | copy]
                      ++ [("snapshot_path", toJSON target) | copy && state /= "passed"]
              context = RunContext target root meta compareInputs
          runSuites opts rid context False selected
    if copy
      then Snapshot.withSnapshot rid root (F.files before) $ \target -> do
        perform target `onException` void (inspectResult (Snapshot.finalize target False))
        void (inspectResult (Snapshot.finalize target True))
      else perform root

-- A running report with no live writer is evidence of an interrupted run.
-- Render this without rewriting the evidence or replaying any commands.
loadReport :: String -> IO Object
loadReport rid = do
  unless (validId rid) (stop 2 "invalid run ID")
  folder <- (</> rid) <$> history
  void (private folder)
  let file = folder </> "report.json"
  doc <- readBounded file >>= either (stop 3) pure . eitherDecodeStrict'
  ensure (K.lookup "id" doc == Just (toJSON rid) && K.lookup "schema" doc == Just (Number 1)) "invalid report"
  state <- str doc "status"
  if state /= "running"
    then pure doc
    else do
      active <- lockBusy (folder </> "lock")
      if active
        then pure doc
        else do
          final <- readBounded file >>= either (stop 3) pure . eitherDecodeStrict'
          if K.lookup "status" final /= Just (String "running")
            then pure final
            else do
              rows <- get final "suites" :: IO [Object]
              let mark row = case K.lookup "status" row of
                    Just (String "running") -> K.insert "status" (String "interrupted") row
                    Just (String "pending") -> K.insert "status" (String "skipped") row
                    _ -> row
              pure (K.insert "status" (String "interrupted") (K.insert "suites" (toJSON (map mark rows)) final))

historyCommand :: String -> [String] -> IO ()
historyCommand cmd ["--help"] =
  putStrLn
    ( "Usage: yolo " ++ cmd ++ case cmd of
        "runs" -> " [--json]"
        "report" -> " ID [--json]"
        _ -> " ID SUITE"
    )
historyCommand cmd args = do
  (asJson, rest) <- flag "--json" args
  case (cmd, rest) of
    ("runs", []) -> do
      root <- history
      entries <- filter validId <$> listDirectory root
      keys <- filterM (\key -> exists (root </> key </> "report.json")) entries
      reports <- reverse . sortOn (K.lookup "started") <$> mapM loadReport keys
      if asJson then C.putStrLn (canonical (object ["schema" .= (1 :: Int), "runs" .= reports])) else mapM_ summary reports
    ("report", [rid]) -> loadReport rid >>= display asJson
    ("logs", [rid, n]) | not asJson && Base.validId (T.pack n) -> do
      doc <- loadReport rid
      rows <- get doc "suites" :: IO [Object]
      ensure (any (\o -> K.lookup "name" o == Just (toJSON n)) rows) "unknown suite"
      folder <- (</> rid </> "suites" </> n) <$> history
      void (private folder)
      forM_ [("stdout.log", stdout), ("stderr.log", stderr)] $ \(filename, sink) ->
        regular (folder </> filename) (const (pure ())) $ \h -> do
          let copy = do
                bytes <- C.hGetSome h 65536
                unless (C.null bytes) (C.hPut sink bytes >> copy)
          copy
    _ -> stop 2 "invalid history arguments"

localArgs :: [String] -> IO (L.Source, Bool, Bool)
localArgs args = do
  (_, a) <- flag "--local" args
  (copy, b) <- flag "--snapshot" a
  (unlocked, c) <- flag "--allow-unlocked" b
  (file, rest) <- option ["--config"] c
  unless (null rest) (stop 2 "unexpected local arguments. Use --fresh for named changes")
  src <- L.discover file
  pure (src, unlocked, copy)

localSelection :: Policy -> L.Source -> IO [Object]
localSelection opts src = choose opts (map suite (toList (V.configSuites (L.config src))))
 where
  suite s = let c = V.suiteCommand s in K.fromList [("name", toJSON (V.unName (V.suiteName s))), ("executable", toJSON (V.unExecutable (V.executable c))), ("arguments", toJSON (V.arguments c))]

preview :: [String] -> IO ()
preview args
  | elem "--help" args = putStrLn "Usage: yolo plan --local [--config FILE] [--suite NAME]... [--snapshot] [--allow-unlocked] [--json]"
  | otherwise = do
      when (any (\k -> elem k args) ["--trust-execution", "--workspace", "--keep-going", "--timeout", "--quiet"]) (stop 2 "invalid preview options")
      (opts, _, rest) <- options ("--trust-execution" : args)
      (src, unlocked, copy) <- localArgs rest
      selected <- localSelection opts src
      checkLocation (L.rootPath src)
      view <- L.withLocalLock True src (F.observe copy src unlocked)
      when (copy && isNothing (F.fingerprint view)) (stop 2 "plain snapshots require declared inputs")
      emit (machine opts) (K.fromList [("schema", Number 1), ("local", Bool True), ("root", toJSON (L.rootPath src)), ("snapshot", Bool copy), ("suites", toJSON selected), ("inventory", F.details view), ("source_sha256", toJSON (F.fingerprint view)), ("files", toJSON (F.files view))])
