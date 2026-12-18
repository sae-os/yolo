module Property (tests, check) where

import qualified Data.List.NonEmpty as NE
import Yolo.Validate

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
  let suite name args = "(suite " <> quote name <> " (command \"make\" " <> T.unwords (map quote args) <> "))"
      document space body = E.encodeUtf8 ("(yolo" <> space <> "(format 1)" <> space <> body <> ")")
  check $ \raw ->
    let args = map (T.filter (/= '\0') . T.pack) raw
        body = suite "b" args <> suite "a" []
        normal = loadConfig (document " " body)
     in normal == loadConfig (document ";test\r\n" body) && case normal of
          Right cfg -> map (\s -> (unName (suiteName s), arguments (suiteCommand s))) (NE.toList (configSuites cfg)) == [("b", args), ("a", [])]
          Left _ -> False
  check $ \n ->
    let s = suite ("x" <> T.pack (show (abs (n :: Integer)))) []
     in case loadConfig (document " " (s <> s)) of
          Left errs -> code (NE.head errs) == "E201"
          Right _ -> False
