module Main (main) where

import Control.Monad (unless, when)
import System.Environment (getArgs)
import System.Exit (ExitCode (..))
import System.Process (readProcessWithExitCode)
import Test.QuickCheck (isSuccess, maxSuccess, quickCheckWithResult, stdArgs)

main :: IO ()
main = do
  args <- getArgs
  let selected name = null args || name `elem` args
  when (selected "unit") $ pure ()
  when (selected "property") $ do
    r <- quickCheckWithResult stdArgs{maxSuccess = 1000} (\s -> reverse (reverse s) == (s :: String))
    unless (isSuccess r) (fail "property failed")
  when (selected "integration") $ do
    result <- readProcessWithExitCode "yolo" [] ""
    unless (result == (ExitSuccess, "Hello, World!\n", "")) (fail (show result))
