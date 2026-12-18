module Yolo.Lexer (Token (..), Kind (..), tokenize, maxBytes) where

import qualified Data.ByteString as B
import Data.Text (Text)
import qualified Data.Text as T
import qualified Data.Text.Encoding as E
import Yolo.Diagnostic
import Yolo.Span

data Token = Token !Span Kind deriving (Show, Eq)
data Kind = Open | Close | Bare Text | Literal Text deriving (Show, Eq)
maxBytes :: Int
maxBytes = 4 * 1024 * 1024

tokenize :: B.ByteString -> Either Diagnostic [Token]
tokenize bytes
  | B.length bytes > maxBytes = Left (problem "E001" "input exceeds 4 MiB")
  | T.any (== '\0') source =
      let p = T.foldl' advance origin (T.takeWhile (/= '\0') source)
       in Left $
            if B.indexMaybe bytes (offset p) == Just 0
              then at (point p) "E002" "embedded NUL byte"
              else at (point p) "E003" "invalid UTF-8"
  | otherwise = scan origin source (0 :: Int) []
 where
  -- A decoding error and a literal NUL are both forbidden. The first
  -- sentinel's byte offset distinguishes them without losing its location.
  source = E.decodeUtf8With (\_ _ -> Just '\0') bytes
  space c = c `elem` (" \t\n\r" :: String)
  scan !p input !count acc = case T.uncons input of
    Nothing -> Right (reverse acc)
    Just (ch, rest)
      | space ch -> scan (advance p ch) rest count acc
      | ch == ';' -> let (body, next) = T.break (== '\n') input in scan (T.foldl' advance p body) next count acc
      | count >= 250000 -> Left (at (point p) "E004" "token limit exceeded")
      | otherwise ->
          let push q k next = scan q next (count + 1) (Token (Span p q) k : acc)
              after = advance p ch
           in case ch of
                '(' -> push after Open rest
                ')' -> push after Close rest
                '"' -> do
                  (q, t, next) <- string p after rest 0 []
                  push q (Literal t) next
                _ ->
                  let (t, next) = T.span (\c -> not (space c || c `elem` ("();\"" :: String))) input
                   in push (T.foldl' advance p t) (Bare t) next

  string begin !p input !size acc
    | size > 65536 = Left (at (Span begin p) "E005" "string exceeds 64 KiB")
    | otherwise = case T.uncons input of
        Nothing -> Left (at (Span begin p) "E006" "unterminated string")
        Just ('"', rest) -> Right (advance p '"', T.pack (reverse acc), rest)
        Just ('\\', rest) -> case T.uncons rest of
          Just (c, next) | c == '"' || c == '\\' -> string begin (advance (advance p '\\') c) next (size + 1) (c : acc)
          _ -> Left (at (point p) "E007" "invalid string escape")
        Just (c, rest) -> let q = advance p c in string begin q rest (size + offset q - offset p) (c : acc)
