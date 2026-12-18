module Main (main) where

import Control.Monad (unless, when)
import qualified Property
import System.Environment (getArgs)
import System.Exit (ExitCode (..))
import System.Process (readProcessWithExitCode)
import qualified Unit

main :: IO ()
main = do
  args <- getArgs
  let selected name = null args || name `elem` args
  when (selected "unit") Unit.tests
  when (selected "property") Property.tests
  when (selected "integration") $ do
    result <- readProcessWithExitCode "yolo" [] ""
    unless (result == (ExitSuccess, "Hello, World!\n", "")) (fail (show result))
