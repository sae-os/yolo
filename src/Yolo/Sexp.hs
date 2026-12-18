module Yolo.Sexp (Sexp (..), Node (..), quote, serialize) where

import Data.Text (Text)
import qualified Data.Text as T
import Yolo.Span

data Sexp = Sexp Span Node deriving (Show, Eq)
data Node = Atom Text | Quoted Text | List [Sexp] deriving (Show, Eq)
quote :: Text -> Text
quote t = "\"" <> T.replace "\"" "\\\"" (T.replace "\\" "\\\\" t) <> "\""
serialize :: Sexp -> Text
serialize (Sexp _ n) = case n of
  Atom t -> t
  Quoted t -> quote t
  List xs -> "(" <> T.intercalate " " (map serialize xs) <> ")"
