module Yolo.Parser (parse, parseTokens) where

import Data.ByteString (ByteString)
import Yolo.Diagnostic
import Yolo.Lexer
import Yolo.Sexp
import Yolo.Span

parse :: ByteString -> Either Diagnostic Sexp
parse input = tokenize input >>= parseTokens

parseTokens :: [Token] -> Either Diagnostic Sexp
parseTokens = go [] [] (0 :: Int)
 where
  go stack acc !depth stream = case (stack, acc, stream) of
    ((s, _) : _, _, []) -> Left (at s "E050" "unclosed list")
    ([], [], []) -> Left (at (point origin) "E051" "expected an expression")
    ([], [x], []) -> Right x
    ([], Sexp s _ : _ : _, []) -> Left (at s "E053" "unexpected extra expression")
    ([], _, Token s Close : _) -> Left (at s "E052" "unmatched closing parenthesis")
    ([], _ : _, Token s _ : _) -> Left (at s "E053" "unexpected extra expression")
    ((s, outer) : more, _, Token stop Close : rest) ->
      go more (Sexp (Span (start s) (end stop)) (List (reverse acc)) : outer) (depth - 1) rest
    (_, _, Token s Open : rest)
      | depth >= 128 -> Left (at s "E054" "nesting exceeds 128 lists")
      | otherwise -> go ((s, acc) : stack) [] (depth + 1) rest
    (_, _, Token s (Bare t) : rest) -> go stack (Sexp s (Atom t) : acc) depth rest
    (_, _, Token s (Literal t) : rest) -> go stack (Sexp s (Quoted t) : acc) depth rest
