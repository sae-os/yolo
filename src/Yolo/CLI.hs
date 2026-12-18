module Yolo.CLI (run) where

import Data.Aeson (Value (..))
import Data.Aeson.Key (toText)
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString.Char8 as C
import Yolo.Plan
import qualified Yolo.Planning as Planning
import Yolo.Saved

import System.FilePath (replaceFileName)
import Yolo.Mess (validateLock)

import Control.Exception (IOException, try)
import qualified Data.ByteString as B
import Data.Char (isControl, isSpace)
import qualified Data.List.NonEmpty as NE
import qualified Data.Text as T
import qualified Data.Text.Encoding as E
import Data.Text.Encoding.Error (lenientDecode)
import System.Exit (ExitCode (..), exitWith)
import System.IO
import System.IO.Error (isDoesNotExistError)
import Yolo.Diagnostic
import Yolo.Lexer (maxBytes)
import Yolo.Validate

data Action = List | Validate | Locked
usage :: String
usage = "Usage: yolo validate [--locked] [--config FILE]\n       yolo list [--config FILE]\n       yolo --help | --version\n" ++ Planning.help ++ "\nUsage: yolo inspect --plan FILE [--json]\n       yolo prepare [CHANGE ... | --plan FILE --trust-plan] [--dest DIR] [-j N] [--json]\n       yolo workspaces | resume ID | clean ID [--dry-run | --force]\n       yolo plan --local [--config FILE] [--snapshot] [--allow-unlocked] [--json]\n       yolo clean --snapshot ID [--dry-run | --force]\n       yolo run --trust-execution [--snapshot | --fresh] [--suite NAME]... [--json]\n       yolo runs | report ID | logs ID SUITE"

run :: String -> [String] -> IO ()
run version argv = case argv of
  [] -> putStrLn usage
  ["--help"] -> putStrLn usage
  ["--version"] -> putStrLn ("yolo " ++ version)
  "inspect" : args -> inspectPlan args
  "plan" : args -> Planning.runPlan args
  "list" : args -> options List args
  "validate" : args -> options Validate args
  _ -> bad
 where
  bad = hPutStrLn stderr usage >> exitWith (ExitFailure 2)
  options List ["--help"] = putStrLn "Usage: yolo list [--config FILE]"
  options Validate ["--help"] = putStrLn "Usage: yolo validate [--locked] [--config FILE]"
  options Validate ["--locked"] = options Locked []
  options Validate ["--locked", "--config", f] = options Locked ["--config", f]
  options Validate ["--config", f, "--locked"] = options Locked ["--config", f]
  options action [] = execute action "yolo.sexp"
  options action ["--config", file@(c : _)] | c /= '-' = execute action file
  options _ _ = bad

execute :: Action -> FilePath -> IO ()
execute action file = do
  result <- try (withBinaryFile file ReadMode (\h -> B.hGet h (maxBytes + 1)))
  case result of
    Left e -> do
      let msg = if isDoesNotExistError e then "configuration not found: " ++ file else show (e :: IOException)
      hPutStr stderr (render file "" (problem "E300" msg))
      exitWith (ExitFailure 4)
    Right bytes -> case loadConfig bytes of
      Left errors -> do
        let source = E.decodeUtf8With lenientDecode bytes
        mapM_ (hPutStr stderr . render file source) (take 50 (NE.toList errors))
        if NE.length errors > 50 then hPutStrLn stderr "Further diagnostics omitted." else pure ()
        exitWith (ExitFailure 2)
      Right cfg -> case action of
        List -> putStr (listing cfg)
        Validate -> putStrLn ("Configuration valid. " ++ count cfg ++ ".")
        Locked -> do
          answer <- validateLock (replaceFileName file "manifest.sexp")
          case answer of
            Left (n, d) -> hPutStr stderr (render file "" d) >> exitWith (ExitFailure n)
            Right summary -> putStrLn ("Configuration valid. " ++ count cfg ++ ".\n" ++ summary)

count :: Config -> String
count cfg = let n = NE.length (configSuites cfg) in show n ++ if n == 1 then " suite" else " suites"

listing :: Config -> String
listing cfg = unlines $ ["Format: " ++ show (configFormat cfg), "", row "SUITE" "COMMAND"] ++ map display suites ++ ["", count cfg]
 where
  suites = NE.toList (configSuites cfg)
  name = T.unpack . unName . suiteName
  width = min 48 (foldr (max . length . name) 5 suites) + 2
  row n cmd = n ++ replicate (max 2 (width - length n)) ' ' ++ cmd
  display s = let cmd = suiteCommand s in row (name s) (unwords (map escape (unExecutable (executable cmd) : arguments cmd)))
  escape t
    | T.null t || T.any (\c -> isSpace c || isControl c || c == '"' || c == '\\') t = show (T.unpack t)
    | otherwise = T.unpack t

inspectPlan :: [String] -> IO ()
inspectPlan args = case filter (/= "--json") args of
  ["--help"] -> putStrLn inspectUsage
  ["--plan", file] | length args <= 3 -> do
    input <- try (withBinaryFile file ReadMode (\h -> B.hGet h (limit + 1)))
    raw <- either (\e -> hPrint stderr (e :: IOException) >> exitWith (ExitFailure 4)) pure input
    case decodePlan raw of
      Left msg -> hPutStrLn stderr ("invalid saved plan: " ++ msg) >> exitWith (ExitFailure 2)
      Right p | "--json" `elem` args -> C.putStrLn (canonical (document p))
      Right p -> case document p of
        Object o -> mapM_ (\(k, v) -> C.putStrLn (canonical (String (toText k)) <> ": " <> canonical v)) (K.toAscList o)
        _ -> exitWith (ExitFailure 2)
  _ -> hPutStrLn stderr inspectUsage >> exitWith (ExitFailure 2)
 where
  inspectUsage = "Usage: yolo inspect --plan FILE [--json]"
