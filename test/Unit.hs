module Unit (tests) where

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
