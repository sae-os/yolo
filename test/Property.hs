module Property (tests, check) where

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
tests = check $ \s -> offset (foldl advance origin s) == B.length (E.encodeUtf8 (T.pack s))
