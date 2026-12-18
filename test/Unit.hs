module Unit (tests) where

import System.Directory (listDirectory)
import Yolo.Validate

import Data.List.NonEmpty (NonEmpty (..))
import Yolo.Config
import Yolo.Suite

import qualified Data.ByteString as B
import Data.Either (isRight)
import Yolo.Parser

import Control.Monad (unless)
import Data.List (isInfixOf)
import Yolo.Diagnostic
import Yolo.Span

tests :: IO ()
tests = do
  let p = foldl advance origin ("λ\n" :: String)
      d = (at (point p) "E201" "duplicate"){related = [(point origin, "original")], hint = Just "rename"}
      text = render "demo" "λ\nx" d
  unless (p == Pos 3 2 1 && all (\s -> isInfixOf s text) ["E201", "demo:2:1", "- original", "^", "help: rename"]) (fail text)
  let limits n gen = map (isRight . parse . gen) [n - 1, n, n + 1] == [True, True, False]
  unless
    ( and
        [ limits 4194304 (\n -> "()" <> B.replicate (n - 2) 32)
        , limits 128 (\n -> B.replicate n 40 <> B.replicate n 41)
        , limits 65536 (\n -> "\"" <> B.replicate n 97 <> "\"")
        , limits 250000 (\n -> "(" <> B.concat (replicate (n - 2) "a ") <> ")")
        ]
    )
    (fail "reader limits")
  mapM_
    ( \(input, c) -> case parse input of
        Left err | code err == c -> pure ()
        _ -> fail c
    )
    [("", "E051"), ("(", "E050"), (")", "E052"), ("() x", "E053"), ("\"a", "E006"), ("\"\\z\"", "E007"), (";\0", "E002"), (";\255", "E003")]
  case parse "(yolo (format 1) (suite \"a\" (command \"make\" \"\" \"a b\")))" >>= decode of
    Right (_, d1 :| []) | argumentTexts d1 == ["", "a b"] -> pure ()
    other -> fail (show other)
  mapM_
    ( \(input, c) -> case parse input >>= decode of
        Left err | code err == c -> pure ()
        _ -> fail c
    )
    [("()", "E100"), ("(yolo)", "E101"), ("(yolo (format 1))", "E103"), ("(yolo (format 1) (format 1))", "E104"), ("(yolo (format 1) (suite bad))", "E105"), ("(yolo (format 1) (suite \"x\" (command make)))", "E108"), ("(yolo (format 1) (suite \"x\" (command \"a\" b)))", "E111")]
  valid <- listDirectory "test/fixtures/valid"
  mapM_
    ( \f -> do
        bytes <- B.readFile ("test/fixtures/valid/" ++ f)
        unless (isRight (loadConfig bytes)) (fail f)
    )
    valid
  mapM_
    ( \(f, c, col) -> do
        bytes <- B.readFile ("test/fixtures/invalid/" ++ f ++ ".sexp")
        case loadConfig bytes of
          Left (err :| _) | code err == c && fmap start (primary err) == Just (Pos (col - 1) 1 col) -> pure ()
          other -> fail (f ++ show other)
    )
    [ ("duplicate-suite", "E201", 53)
    , ("duplicate-command", "E107", 43)
    , ("invalid-suite-name", "E200", 25)
    , ("missing-command", "E106", 18)
    , ("unknown-field", "E109", 18)
    , ("empty-executable", "E202", 38)
    , ("unsupported-format", "E102", 7)
    , ("missing-format", "E101", 1)
    , ("unterminated-string", "E006", 7)
    , ("multiple-expressions", "E053", 4)
    ]
  case loadConfig "(yolo (format 1)(suite \"A\" (command \" \"))(suite \"b\" (command \"a\n\")))" of
    Left errs | fmap code errs == ("E200" :| ["E202", "E202"]) -> pure ()
    other -> fail (show other)
