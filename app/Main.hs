module Main (main) where

import Data.Version (showVersion)
import Paths_yolo (version)
import System.Environment (getArgs)
import System.IO (hSetEncoding, stderr, stdout, utf8)
import Yolo.CLI (run)

main :: IO ()
main = do
  mapM_ (\h -> hSetEncoding h utf8) [stdout, stderr]
  getArgs >>= run (showVersion version)
