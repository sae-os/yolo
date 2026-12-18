module Planning where

import Data.Either (isLeft, isRight)
import Yolo.Changes
import Yolo.Parser

import Control.Monad (unless)
import Data.Aeson (eitherDecodeStrict')
import qualified Data.ByteString as B
import qualified Data.Map.Strict as M
import Yolo.Baseline

tests :: IO ()
tests = do
  bytes <- B.readFile "test/fixtures/list-locked.json"
  Right (Baseline "SaeOS" ps) <- pure (eitherDecodeStrict' (bytes <> B.replicate 1048576 32))
  unless (M.size ps == 3 && not (validRemote "https://u:p@host/x") && validRemote "ssh://git@host:22/x") (fail "listing")
  let decodeOne b = parse b >>= decodeChanges (Baseline "SaeOS" ps)
  unless (isRight (decodeOne "(integration (format 1)(change \"x\" (project \"system\")(commit \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\")))") && isLeft (decodeOne "(integration (format 1)(change \"x\"))")) (fail "change decoding")
