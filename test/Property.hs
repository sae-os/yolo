module Property (tests, check) where

import Yolo.Diagnostic
import Yolo.Parser
import Yolo.Sexp

import Control.Monad (unless)
import qualified Data.ByteString as B
import qualified Data.Text as T
import qualified Data.Text.Encoding as E
import Test.QuickCheck (Testable, isSuccess, maxSuccess, quickCheckWithResult, stdArgs, usedSeed, usedSize)
import Yolo.Span

check :: (Testable a) => a -> IO ()
check prop = do
  r <- quickCheckWithResult stdArgs{maxSuccess = 1000} prop
  unless (isSuccess r) (fail ("seed and size: " ++ show (usedSeed r, usedSize r)))
tests :: IO ()
tests = do
  check $ \s -> offset (foldl advance origin s) == B.length (E.encodeUtf8 (T.pack s))
  check $ \s ->
    let t = T.filter (/= '\0') (T.pack s)
        bytes = E.encodeUtf8 ("(x " <> quote t <> ")")
     in case parse bytes of
          Right expr@(Sexp (Span a b) (List [_, Sexp _ (Quoted x)])) -> x == t && E.encodeUtf8 (serialize expr) == bytes && a == origin && offset b == B.length bytes
          _ -> False
  check $ \xs ->
    let bytes = B.pack xs
     in case parse bytes of
          Left err -> maybe True (\s -> start s <= end s && offset (end s) <= B.length bytes) (primary err)
          Right expr -> not (null (show expr))
