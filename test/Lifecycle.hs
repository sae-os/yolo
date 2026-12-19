module Main where

import Control.Exception
import Control.Monad
import Data.Aeson
import qualified Data.ByteString.Char8 as B
import Data.List (isPrefixOf)
import System.Directory
import System.Environment
import System.Exit
import System.FilePath
import System.Process
import System.Timeout
import Yolo.Storage
import Yolo.Workspace (command, get, str)

ssh, manifest :: String
ssh = "set -eu\nif [[ \"$1\" == -G ]]; then exit 0; fi\ncase \"${!#}\" in\n \"git-upload-pack '/parent'\") repo=parent ;;\n \"git-upload-pack '/child'\") repo=child ;;\n \"git-upload-pack '/fork'\") repo=fork ;;\n \"git-upload-pack '/dist'\") repo=dist ;;\n *) exit 30 ;;\nesac\ntest ! -e \"$HOME/fail-$repo\" || exit 20\nexec git upload-pack \"$HOME/$repo\"\n"
manifest = "(workspace (format 1) (name \"Distribution\")\n(project \"child\" (parent \"parent\") (path \"src/child\") (remote \"ssh://git@host/child\") (branch \"main\"))\n(project \"parent\" (path \"src\") (remote \"ssh://git@host/parent\") (branch \"main\")))"
invoke :: Int -> String -> [String] -> IO String
invoke expected exe args = do
  result <- timeout 45000000 (readProcessWithExitCode exe args "")
  case result of
    Just (code, out, _) | code == if expected == 0 then ExitSuccess else ExitFailure expected -> pure out
    _ -> fail (show (exe, args, result))

yolo :: [String] -> IO Object
yolo args = invoke 0 "yolo" (args ++ ["--json"]) >>= either fail pure . eitherDecodeStrict' . B.pack
reject :: Int -> [String] -> IO ()
reject n = void . invoke n "yolo"

gitCmd :: [String] -> IO String
gitCmd args = takeWhile (/= '\n') <$> invoke 0 "git" args
commit :: IO String
commit = gitCmd ["add", "."] >> gitCmd ["commit", "-qm", "fixture"] >> gitCmd ["rev-parse", "HEAD"]

main :: IO ()
main = do
  tmp <- getTemporaryDirectory >>= canonicalizePath
  home <- (tmp </>) <$> uuid
  bracket_ (createDirectory home) (removePathForcibly home) $ withCurrentDirectory home $ do
    getEnvironment >>= mapM_ (unsetEnv . fst) . filter (isPrefixOf "GIT_" . fst)
    forM_ [("HOME", home), ("XDG_DATA_HOME", home </> "data"), ("XDG_CONFIG_HOME", home), ("GIT_CONFIG_NOSYSTEM", "1"), ("GIT_SSH_COMMAND", "bash \"$HOME/ssh\"")] (uncurry setEnv)
    forM_ ["GIT_AUTHOR_", "GIT_COMMITTER_"] $ \key -> setEnv (key ++ "NAME") "Example" >> setEnv (key ++ "EMAIL") "x@example.org"
    writeFile "ssh" ssh
    forM_ ["parent", "child", "fork", "dist"] $ \n -> do
      createDirectory n
      withCurrentDirectory n $ do
        void (gitCmd ["init", "-q", "-b", "main"])
        writeFile "file" n
        writeFile ".gitignore" "/src/\n/child/\n/build/\n"
        void commit
    payload <- command home "head" ["-c", "70000", "/dev/zero"]
    unless (B.length payload == 70000) (fail "short subprocess output")
    forkOid <- withCurrentDirectory "fork" (gitCmd ["rev-parse", "HEAD"])
    let saved = home </> "plan"
    direct <- withCurrentDirectory "dist" $ do
      void (gitCmd ["remote", "add", "origin", "ssh://git@host/dist"])
      writeFile "manifest.sexp" manifest
      writeFile "yolo.sexp" "(yolo (format 1)(suite \"fail\" (command \"false\"))(suite \"lock\" (command \"printf\" \"literal\"))(suite \"slow\" (command \"sleep\" \"10\")))"
      writeFile "integration.sexp" ("(integration (format 1)(change \"patch\" (project \"child\")(remote \"ssh://git@host/fork\")(commit \"" ++ forkOid ++ "\")))")
      void (invoke 0 "mess" ["init"])
      void (invoke 0 "mess" ["update"])
      void commit
      invoke 0 "yolo" ["plan", "patch", "--strict", "--json"] >>= writeFile saved
      yolo ["prepare", "patch"]
    tree <- str direct "path"
    withCurrentDirectory (tree </> "src/child") $ do
      reject 2 ["run", "patch", "--trust-execution"]
      preview <- yolo ["plan", "--local"]
      actual <- str preview "root"
      unless (actual == tree) (fail "nested discovery")
      local <- yolo ["run", "--trust-execution", "--suite", "lock"]
      True <- get local "local"
      snapshotRun <- yolo ["run", "--snapshot", "--trust-execution", "--suite", "lock"]
      True <- get snapshotRun "snapshot"
      pure ()
    key <- str direct "id"
    let runArgs = ["run", "--workspace", key, "--trust-execution", "--json"]
        checkRun code args expected = do
          text <- invoke code "yolo" (runArgs ++ args)
          doc <- either fail pure (eitherDecodeStrict' (B.pack text))
          rows <- get doc "suites" :: IO [Object]
          states <- mapM (flip str "status") rows
          unless (states == expected) (fail text)
          pure doc
    reject 2 ["run", "--workspace", key]
    reject 2 (runArgs ++ ["--suite", "invalid"])
    void (checkRun 1 ["--suite", "lock", "--suite", "fail"] ["failed", "skipped"])
    void (checkRun 1 ["--keep-going", "--timeout", "1"] ["failed", "passed", "timeout"])
    passed <- checkRun 0 ["--suite", "lock"] ["passed"]
    False <- get passed "modified"
    actualWorkspace <- str passed "workspace"
    unless (actualWorkspace == key) (fail "managed workspace identity")
    let rec = home </> "data/yolo" </> key
    withCurrentDirectory tree $ do
      "fork" <- readFile "src/child/file"
      actual <- gitCmd ["-C", "src/child", "rev-parse", "HEAD"]
      unless (actual == forkOid) (fail "fork mismatch")
      void (invoke 0 "mess" ["sync"])
      void (invoke 0 "mess" ["status", "--check"])
      void (invoke 3 "mess" ["update"])
    withLock False (rec </> "lock") $ \_ -> reject 5 ["clean", key] >> reject 5 ["resume", key]
    False <- yolo ["clean", key, "--dry-run"] >>= flip get "protected"
    withLock True (tree </> ".mess/operation.lock") $ \_ -> reject 5 ["clean", key, "--force"]
    createDirectory (tree </> "build")
    writeFile (tree </> "build/private") "keep"
    edited <- checkRun 0 ["--suite", "lock"] ["passed"]
    True <- get edited "modified"
    reject 3 ["clean", key]
    void (yolo ["clean", key, "--force"])
    False <- exists tree
    runId <- str passed "id"
    savedReport <- yolo ["report", runId]
    unless (savedReport == passed) (fail "report changed after cleanup")
    "literal" <- invoke 0 "yolo" ["logs", runId, "lock"]
    entries <- yolo ["runs"] >>= flip get "runs" :: IO [Object]
    unless (elem passed entries) (fail "missing run")
    reject 2 ["logs", runId, ".."]
    reject 2 ["run", "--plan", saved, "--trust-execution"]
    fresh <- yolo ["run", "--plan", saved, "--trust-plan", "--trust-execution", "--suite", "lock"]
    "passed" <- str fresh "status"
    freshKey <- str fresh "workspace"
    void (yolo ["clean", freshKey])

    other <- yolo ["prepare", "--plan", saved, "--trust-plan"]
    path <- str other "path"
    oid <- str other "id"
    withCurrentDirectory (path </> "src") $ do
      old <- gitCmd ["rev-parse", "HEAD"]
      writeFile "file" "local"
      void commit
      void (gitCmd ["checkout", "-q", "--detach", old])
    reject 3 ["clean", oid]
    void (yolo ["clean", oid, "--force"])
    let args = ["prepare", "--plan", saved, "--dest", "publish"]
    reject 2 args
    writeFile "fail-fork" ""
    reject 4 (args ++ ["--trust-plan"])
    removeFile "fail-fork"
    [pending] <- yolo ["workspaces"] >>= flip get "workspaces"
    pidKey <- str pending "id"
    "syncing" <- str pending "phase"
    let staging = ".yolo-" ++ pidKey
    renameDirectory staging "swapped"
    createDirectory staging
    reject 3 ["clean", pidKey, "--force"]
    removeDirectory staging
    renameDirectory "swapped" staging
    createDirectory "publish"
    reject 3 ["resume", pidKey]
    removeDirectory "publish"
    resumed <- yolo ["resume", pidKey]
    forM_ ["plan_sha256", "execution_sha256"] $ \k -> do
      expected <- str direct k
      result <- str resumed k
      unless (expected == result) (fail "fingerprint mismatch")
    reject 3 ["clean", pidKey, "--force"]
    "fork" <- readFile "publish/src/child/file"
    [] <- yolo ["workspaces"] >>= flip get "workspaces" :: IO [Object]
    createDirectory "plain"
    withCurrentDirectory "plain" $ do
      writeFile "yolo.sexp" "(yolo (format 1)(inputs (include \"input\"))(suite \"modify\" (command \"sh\" \"-c\" \"echo edited >input\"))(suite \"bad\" (command \"false\")))"
      writeFile "input" "one"
      let localRun = ["run", "--trust-execution", "--suite", "modify"]
      snap <- yolo (localRun ++ ["--snapshot"])
      False <- get snap "inputs_changed"
      True <- get snap "snapshot_changed"
      "one" <- readFile "input"
      changed <- yolo localRun
      True <- get changed "inputs_changed"
      failed <- invoke 1 "yolo" ["run", "--snapshot", "--trust-execution", "--suite", "bad", "--json"] >>= either fail pure . eitherDecodeStrict' . B.pack
      retainedPath <- str failed "snapshot_path"
      retainedId <- str failed "id"
      writeFile (retainedPath </> "input") "save"
      let clean = ["clean", "--snapshot", retainedId]
      reject 3 clean
      "save" <- readFile (retainedPath </> "input")
      void (invoke 0 "yolo" (clean ++ ["--force"]))
      False <- doesDirectoryExist retainedPath
      pure ()
    withCurrentDirectory "parent" $ do
      writeFile "yolo.sexp" "(yolo (format 1)(suite \"bytes\" (command \"sh\" \"-c\" \"test ! -e .git && test ! -e build && grep -qx working file\")))"
      writeFile "file" "staged"
      void (gitCmd ["add", "file"])
      let previewHash = yolo ["plan", "--local"] >>= flip str "source_sha256"
      forM_ ["assume-unchanged", "skip-worktree"] $ \flag -> do
        void (gitCmd ["update-index", "--" ++ flag, "file"])
        beforeEdit <- previewHash
        writeFile "file" "hidden"
        afterEdit <- previewHash
        unless (beforeEdit /= afterEdit) (fail flag)
        writeFile "file" "staged"
        void (gitCmd ["update-index", "--no-" ++ flag, "file"])
      stagedHash <- previewHash
      writeFile "file" "working\n"
      workingHash <- previewHash
      createDirectory "build"
      writeFile "build/output" "ignored"
      ignoredHash <- previewHash
      unless (stagedHash /= workingHash && workingHash == ignoredHash) (fail "working inputs")
      void (yolo ["run", "--snapshot", "--trust-execution"])
      "staged" <- gitCmd ["show", ":file"]
      pure ()
    putStrLn "Offline lifecycle passed"
