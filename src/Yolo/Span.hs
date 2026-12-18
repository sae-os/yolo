module Yolo.Span (Pos (..), Span (..), origin, advance, point) where

import Data.Char (ord)

data Pos = Pos {offset :: !Int, line :: !Int, column :: !Int} deriving (Show, Eq, Ord)
data Span = Span {start :: !Pos, end :: !Pos} deriving (Show, Eq, Ord)
origin :: Pos
origin = Pos 0 1 1
point :: Pos -> Span
point p = Span p p
advance :: Pos -> Char -> Pos
advance (Pos b l _) '\n' = Pos (b + 1) (l + 1) 1
advance (Pos b l c) ch = Pos (b + width) l (c + 1)
 where
  width
    | ord ch < 128 = 1
    | ord ch < 2048 = 2
    | ord ch < 65536 = 3
    | otherwise = 4
