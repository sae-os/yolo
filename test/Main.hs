module Main (main) where

import Control.Monad (when)
import qualified Integration
import qualified Planning
import qualified Property
import qualified Storage
import qualified Supervisor
import System.Environment (getArgs)
import qualified Unit

main :: IO ()
main = do
  args <- getArgs
  let selected name = null args || name `elem` args
  when (selected "unit") (Unit.tests >> Planning.tests >> Storage.tests >> Supervisor.tests)
  when (selected "property") Property.tests
  when (selected "integration") Integration.tests
