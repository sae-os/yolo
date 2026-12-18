module Yolo.Diagnostic (Diagnostic (..), problem, at, render) where

import Data.Char (isControl)
import Data.Text (Text)
import qualified Data.Text as T
import Yolo.Span

data Diagnostic = Diagnostic {code :: String, message :: String, primary :: Maybe Span, related :: [(Span, String)], hint :: Maybe String} deriving (Show, Eq)
problem :: String -> String -> Diagnostic
problem c m = Diagnostic c m Nothing [] Nothing
at :: Span -> String -> String -> Diagnostic
at s c m = (problem c m){primary = Just s}

render :: FilePath -> Text -> Diagnostic -> String
render file input d =
  unlines $
    ["error[" ++ code d ++ "]: " ++ message d]
      ++ maybe [] location (primary d)
      ++ concatMap (excerpt '-') (related d)
      ++ maybe [] (\s -> excerpt '^' (s, "")) (primary d)
      ++ maybe [] (\h -> ["help: " ++ h]) (hint d)
 where
  location (Span (Pos _ l c) _) = ["  --> " ++ file ++ ":" ++ show l ++ ":" ++ show c]
  excerpt marker (Span (Pos _ l c) stop, label) =
    let raw = T.takeWhile (/= '\n') (skip (l - 1) input)
        skip n t
          | n <= 0 = t
          | otherwise = skip (n - 1) (T.drop 1 (T.dropWhile (/= '\n') t))
        left = max 0 (c - 81)
        snippet = T.unpack (T.take 160 (T.drop left raw))
        width = if line stop == l then column stop - c else 1
        clean ch = if isControl ch then ' ' else ch
     in [ "  " ++ show l ++ " | " ++ map clean snippet
        , replicate (2 + length (show l)) ' ' ++ " | " ++ replicate (c - 1 - left) ' ' ++ replicate (max 1 (min 80 width)) marker ++ if null label then "" else " " ++ label
        ]
