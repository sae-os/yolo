module Integration (tests) where

import Control.Monad (unless)
import System.Directory (findExecutable)
import System.Environment (setEnv)
import System.Exit (ExitCode (..))
import System.Process (readProcessWithExitCode)

tests :: IO ()
tests = do
  Just bin <- findExecutable "yolo"
  setEnv "PATH" "/no-tools"
  let check args status out err = do
        actual <- readProcessWithExitCode bin args ""
        unless (actual == (status, out, err)) (fail (show (args, actual)))
      ok args out = check args ExitSuccess out ""
      file cmd f = [cmd, "--config", "test/fixtures/valid/" ++ f ++ ".sexp"]
      usage = "Usage: yolo (validate | list) [--config FILE]\n       yolo --help | --version\n"
  ok [] usage
  ok ["--help"] usage
  ok ["--version"] "yolo 0.0.0\n"
  ok ["list", "--help"] "Usage: yolo list [--config FILE]\n"
  ok ["validate", "--help"] "Usage: yolo validate [--config FILE]\n"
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
