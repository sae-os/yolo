{-# LANGUAGE TemplateHaskell #-}

module Main (main) where

import Data.Version (showVersion)
import Language.Haskell.TH.Syntax (addDependentFile, lift, runIO)
import Paths_yolo (version)
import System.Environment (getArgs, getExecutablePath)
import System.IO (hSetEncoding, stderr, stdout, utf8)
import System.Posix.Process (executeFile)
import Yolo.CLI (run)

main :: IO ()
main = do
  mapM_ (\h -> hSetEncoding h utf8) [stdout, stderr]
  args <- getArgs
  case args of
    cmd : _ | cmd `elem` ["prepare", "workspaces", "resume", "clean"] -> do
      self <- getExecutablePath
      executeFile "python3" True (["-I", "-c", helper, self] ++ args) Nothing
    _ -> run (showVersion version) args

helper :: String
helper =
  $( do
       let path = "src/workspace.py"
       addDependentFile path
       runIO (readFile path) >>= lift
   )
