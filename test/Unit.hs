module Unit (tests) where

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
