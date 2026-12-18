module Integration (tests) where

import Data.List (isInfixOf)

import Control.Exception (bracket)
import Control.Monad (unless)
import System.Directory
import System.Environment (setEnv)
import System.Exit (ExitCode (..))
import System.FilePath ((</>))
import System.IO (hClose, openTempFile)
import System.Process (readProcessWithExitCode)

tests :: IO ()
tests = do
  Just bin <- findExecutable "yolo"
  Just shell <- findExecutable "sh"
  absolute <- makeAbsolute bin
  setEnv "PATH" "/no-tools"
  let check args status out err = do
        actual <- readProcessWithExitCode absolute args ""
        unless (actual == (status, out, err)) (fail (show (args, actual)))
      ok args out = check args ExitSuccess out ""
      file cmd f = [cmd, "--config", "test/fixtures/valid/" ++ f ++ ".sexp"]
      usage = "Usage: yolo validate [--locked] [--config FILE]\n       yolo list [--config FILE]\n       yolo --help | --version\nUsage: yolo plan [CHANGE ... | --all] [--config FILE] [--overrides FILE] [--source PROJECT=CHANGE]... [--strict] [--json]\nUsage: yolo inspect --plan FILE [--json]\n       yolo prepare [CHANGE ... | --plan FILE --trust-plan] [--dest DIR] [-j N] [--json]\n       yolo workspaces | resume ID | clean ID [--dry-run | --force]\n       yolo plan --local [--config FILE] [--snapshot] [--allow-unlocked] [--json]\n       yolo clean --snapshot ID [--dry-run | --force]\n       yolo run --trust-execution [--snapshot | --fresh] [--suite NAME]... [--json]\n       yolo runs | report ID | logs ID SUITE\n"
  ok [] usage
  ok ["--help"] usage
  ok ["--version"] "yolo 0.0.0\n"
  ok ["list", "--help"] "Usage: yolo list [--config FILE]\n"
  ok ["validate", "--help"] "Usage: yolo validate [--locked] [--config FILE]\n"
  ok (file "validate" "minimal") "Configuration valid. 1 suite.\n"
  ok (file "validate" "multiple-suites") "Configuration valid. 2 suites.\n"
  ok (file "list" "multiple-suites") "Format: 1\n\nSUITE  COMMAND\na      make\nb      make\n\n2 suites\n"
  ok (file "list" "empty-argument") "Format: 1\n\nSUITE  COMMAND\nx      x \"\"\n\n1 suite\n"
  check ["list", "--config"] (ExitFailure 2) "" usage
  check ["validate", "--config", "missing"] (ExitFailure 4) "" "error[E300]: configuration not found: missing\n"
  let dup = "test/fixtures/invalid/duplicate-suite.sexp"
      excerpt = "  1 | (yolo (format 1) (suite \"a\" (command \"make\"))(suite \"a\" (command \"make\")))"
  check
    ["validate", "--config", dup]
    (ExitFailure 2)
    ""
    ( unlines
        [ "error[E201]: duplicate suite identifier 'a'"
        , "  --> " ++ dup ++ ":1:53"
        , excerpt
        , "    | " ++ replicate 24 ' ' ++ "--- first declared here"
        , excerpt
        , "    | " ++ replicate 52 ' ' ++ "^^^"
        , "help: choose a unique suite identifier"
        ]
    )
  let locked = file "validate" "minimal" ++ ["--locked"]
  check locked (ExitFailure 4) "" "error[E400]: cannot run mess, check that MESS is on PATH\n"
  tmp <- getTemporaryDirectory
  let acquire = do
        (dir, h) <- openTempFile tmp "yolo tests"
        hClose h
        removeFile dir
        createDirectory dir
        pure dir
  bracket acquire removePathForcibly $ \dir -> do
    setEnv "PATH" dir
    let fake body = do
          let path = dir </> "mess"
          writeFile path ("#!" ++ shell ++ "\n[ \"$*\" = 'validate --locked --json --manifest test/fixtures/valid/manifest.sexp' ] || exit 9\n" ++ body ++ "\n")
          perms <- getPermissions path
          setPermissions path perms{executable = True}
        reply status json = fake ("echo '" ++ json ++ "'\nexit " ++ show (status :: Int))
        good schema = "{\"schema\":" ++ schema ++ ",\"command\":\"validate\",\"locked\":true,\"success\":true,\"workspace\":\"Demo\",\"projects\":2,\"pins\":2,\"errors\":[]}"
        invalid = check locked (ExitFailure 4) "" "error[E403]: invalid or incompatible MESS validation response\n"
    reply 0 (good "1")
    ok locked "Configuration valid. 1 suite.\nDistribution: Demo\nLockfile valid. 2 projects, 2 pins.\n"
    reply 1 (good "1")
    invalid
    reply 0 "malformed"
    invalid
    reply 0 (good "2")
    invalid
    mapM_
      ( \n -> do
          reply n "{\"schema\":1,\"command\":\"validate\",\"locked\":true,\"success\":false,\"workspace\":null,\"projects\":null,\"pins\":null,\"errors\":[{\"code\":\"E610\",\"message\":\"bad lock\"}]}"
          check locked (ExitFailure n) "" "error[E404]: E610: bad lock\n"
      )
      [1, 2, 3, 4]
    fake "kill -TERM $$"
    check locked (ExitFailure 4) "" "error[E402]: MESS terminated by signal\n"
    fake "i=0; while [ $i -lt 1200 ]; do printf '%1024s' x >&2; i=$((i+1)); done"
    check locked (ExitFailure 4) "" "error[E401]: MESS output exceeds 1 MiB\n"
    withCurrentDirectory dir $ do
      writeFile "yolo.sexp" "(yolo (format 1)(suite \"test\" (command \"mess\" \"$(touch BAD)\")))"
      before <- listDirectory "."
      (ExitSuccess, previewText, "") <- readProcessWithExitCode absolute ["plan", "--local", "--json"] ""
      unless (isInfixOf "\"source_sha256\":null" previewText) (fail previewText)
      ok ["validate"] "Configuration valid. 1 suite.\n"
      ok ["list"] "Format: 1\n\nSUITE  COMMAND\ntest   mess \"$(touch BAD)\"\n\n1 suite\n"
      after <- listDirectory "."
      unless (before == after) (fail "unexpected files")
    fixture <- readFile "test/fixtures/list-locked.json"
    writeFile (dir </> "mess") ("#!" ++ shell ++ "\n[ \"$1\" = list ] || exit 9\nprintf '%1048577s' ' '\necho '" ++ fixture ++ "'\n")
    withCurrentDirectory dir $ do
      let plan args = readProcessWithExitCode absolute ("plan" : "--json" : args) ""
          change n url = "(change \"" ++ n ++ "\" (project \"system\") (remote \"https://host/" ++ url ++ "\")(commit \"" ++ replicate 40 'a' ++ "\"))"
      writeFile "integration.sexp" "invalid"
      (ExitSuccess, base, warning) <- plan []
      unless ("W501" `isInfixOf` warning && "\"reproducible\":false" `isInfixOf` base) (fail base)
      (ExitFailure 3, "", _) <- plan ["--strict"]
      (ExitFailure 2, "", _) <- plan ["--all", "a"]
      writeFile "integration.sexp" ("(integration (format 1)" ++ change "a" "one" ++ change "b" "two" ++ ")")
      (ExitFailure 3, "", _) <- plan ["--all"]
      (ExitSuccess, selected, _) <- plan ["--all", "--source", "system=b"]
      writeFile "saved.json" selected
      (ExitSuccess, roundTrip, "") <- readProcessWithExitCode absolute ["inspect", "--json", "--plan", "saved.json"] ""
      unless (roundTrip == selected) (fail "inspect changed plan")
      unless ("\"via\":\"cli\"" `isInfixOf` selected) (fail selected)
      again <- plan ["a", "b", "--source", "system=b"]
      unless (again == (ExitSuccess, selected, warning)) (fail (show again))
      writeFile "integration.sexp" ("(integration (format 1)" ++ change "a" "one" ++ change "b" "two" ++ "(resolve-source \"system\" (from \"b\")))")
      (ExitSuccess, resolved, _) <- plan ["--all"]
      unless ("\"via\":\"file\"" `isInfixOf` resolved) (fail resolved)
      (ExitFailure 3, "", _) <- plan ["--all", "--source", "system=a"]
      (ExitSuccess, _, _) <- plan ["a"]
      (ExitFailure 2, "", _) <- plan ["unknown"]
      pure ()
