module Yolo.Planning (runPlan, help) where

import Control.Monad (forM_, unless, when)
import Data.Aeson (eitherDecodeStrict')
import qualified Data.ByteString as B
import qualified Data.ByteString.Char8 as C
import qualified Data.List.NonEmpty as NE
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import qualified Data.Text as T
import qualified Data.Text.Encoding as E
import Data.Text.Encoding.Error (lenientDecode)
import System.Exit
import System.FilePath
import System.IO
import System.IO.Error (tryIOError)
import Yolo.Baseline
import Yolo.Changes
import Yolo.Diagnostic
import Yolo.Distribution
import Yolo.Graph
import Yolo.Lexer (maxBytes)
import Yolo.Mess (listing)
import Yolo.Parser
import Yolo.Plan
import Yolo.Resolve
import Yolo.Validate (loadConfig)

data Options = Options {config, overrideFile :: Maybe FilePath, everything, json, strictMode :: Bool, names :: S.Set Id, choices :: Choices}
help :: String
help = "Usage: yolo plan [CHANGE ... | --all] [--config FILE] [--overrides FILE] [--source PROJECT=CHANGE]... [--strict] [--json]"

options :: [String] -> Maybe Options
options = go (Options Nothing Nothing False False False mempty mempty)
 where
  pathArg f = not (null f || take 1 f == "-")
  go o []
    | everything o && not (null (names o)) = Nothing
    | not (everything o) && null (names o) && (overrideFile o /= Nothing || not (null (choices o))) = Nothing
    | otherwise = Just o
  go o ("--all" : xs) | not (everything o) = go o{everything = True} xs
  go o ("--strict" : xs) | not (strictMode o) = go o{strictMode = True} xs
  go o ("--json" : xs) | not (json o) = go o{json = True} xs
  go o ("--config" : f : xs) | config o == Nothing && pathArg f = go o{config = Just f} xs
  go o ("--overrides" : f : xs) | overrideFile o == Nothing && pathArg f = go o{overrideFile = Just f} xs
  go o ("--source" : v : xs) | [p, n] <- T.splitOn "=" (T.pack v), validId p, validId n, M.notMember p (choices o) = go o{choices = M.insert p n (choices o)} xs
  go o (x : xs) | validId (T.pack x) = go o{names = S.insert (T.pack x) (names o)} xs
  go _ _ = Nothing

stop :: Int -> String -> IO a
stop n msg = hPutStrLn stderr msg >> exitWith (ExitFailure n)
readInput :: FilePath -> IO B.ByteString
readInput f = tryIOError (withBinaryFile f ReadMode (\h -> B.hGet h (maxBytes + 1))) >>= either (stop 4 . ("error[E300]: " ++) . show) pure

runPlan :: [String] -> IO ()
runPlan ["--help"] = putStrLn help
runPlan args = do
  o <- maybe (stop 2 help) pure (options args)
  let file = maybe "yolo.sexp" id (config o)
      root = takeDirectory file
      changesFile = maybe (root </> "integration.sexp") id (overrideFile o)
      report n f bytes = stop n . render f (E.decodeUtf8With lenientDecode bytes)
  input <- readInput file
  cfg <- either (report 2 file input . NE.head) pure (loadConfig input)
  bytes <- listing (root </> "manifest.sexp") >>= either (\(n, d) -> stop n (render "" "" d)) pure
  base <- either (stop 4 . ("error[E405]: invalid MESS listing: " ++)) pure (eitherDecodeStrict' bytes)
  content <- if everything o || not (null (names o)) then Just <$> readInput changesFile else pure Nothing
  (cs, files) <- case content of
    Nothing -> pure (mempty, mempty)
    Just b -> either (report 2 changesFile b) pure (parse b >>= decodeChanges base)
  let roots = if everything o then M.keysSet cs else names o
      failed d = report (if code d == "E510" then 2 else 3) changesFile (maybe B.empty id content) d
  order <- either failed pure (select cs roots)
  let selected = M.restrictKeys cs (S.fromList order)
  effective <- either failed pure (resolve base selected files (choices o))
  dist <- inspect root (takeFileName file) base
  unless (null (reasons dist)) $ do
    let msg = "distribution is not reproducible: " ++ T.unpack (T.intercalate ", " (reasons dist))
    when (strictMode o) (stop 3 ("error[E515]: " ++ msg))
    hPutStrLn stderr ("warning[W501]: " ++ msg)
  let plan = buildPlan cfg dist base roots selected order effective
  if json o
    then C.putStrLn (canonical (document plan))
    else do
      let Baseline ws _ = base
          changed = S.fromList (map target (M.elems selected))
      putStrLn ("Integration plan — " ++ T.unpack ws)
      forM_ (M.toList effective) $ \(p, e) -> do
        let how = if S.member p changed then "override" else "locked"
        putStrLn (T.unpack p ++ "  " ++ how ++ "  " ++ T.unpack (commit e) ++ "  " ++ T.unpack (url e))
        forM_ (decision e) $ \(n, via) -> putStrLn ("  source " ++ T.unpack n ++ " via " ++ T.unpack via)
      putStrLn (show (M.size effective) ++ " projects, " ++ show (S.size changed) ++ " overrides")
      putStrLn ("Execution SHA-256  " ++ executionHash plan)
      putStrLn ("Plan SHA-256       " ++ planHash plan)
