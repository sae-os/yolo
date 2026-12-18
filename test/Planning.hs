module Planning where

import Data.Aeson (object, (.=))
import Yolo.Plan
import Yolo.Saved
import Yolo.Validate (loadConfig)

import Yolo.Distribution

import Yolo.Resolve

import qualified Data.Set as S
import qualified Data.Text as T
import Property (check)
import Yolo.Graph
import Yolo.Span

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
  let inputs x = loadConfig ("(yolo (format 1)(inputs (include \"" <> x <> "\"))(suite \"x\" (command \"true\")))")
  unless (isRight (inputs ".config") && all (isLeft . inputs) ["../x", "a/.git/x", "/x", "a//b", "*.o"]) (fail "inputs")
  bytes <- B.readFile "test/fixtures/list-locked.json"
  Right (Baseline "SaeOS" ps) <- pure (eitherDecodeStrict' (bytes <> B.replicate 1048576 32))
  unless (M.size ps == 3 && not (validRemote "https://u:p@host/x") && validRemote "ssh://git@host:22/x") (fail "listing")
  let decodeOne b = parse b >>= decodeChanges (Baseline "SaeOS" ps)
  unless (isRight (decodeOne "(integration (format 1)(change \"x\" (project \"system\")(commit \"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\")))") && isLeft (decodeOne "(integration (format 1)(change \"x\"))")) (fail "change decoding")
  let node ds ts = Change (point origin) "system" "https://host/x" (T.replicate 40 "a") ds ts
      pair = M.fromList [("a", node (S.singleton "b") (S.singleton "b")), ("b", node (S.singleton "a") mempty)]
  unless (isLeft (select pair (S.singleton "a"))) (fail "cycle")
  check $ \raw ->
    let names = map (T.pack . show) [0 .. length (raw :: [Bool])]
        rows = zipWith3 (\a b dep -> (a, if dep then node (S.singleton b) mempty else node mempty (S.singleton b))) names (drop 1 names) raw ++ [(last names, node mempty mempty)]
        graph = M.fromList rows
        result = select graph (S.singleton "0")
     in case result of
          Left _ -> False
          Right xs -> let positions = M.fromList (zip xs [0 :: Int ..]) in length xs == length names && all (\(n, c) -> all (\p -> M.lookup p positions < M.lookup n positions) (requires c)) rows && result == select (M.fromList (reverse rows)) (M.keysSet graph)
  let a = node mempty mempty
      b = a{source = "https://other/x"}
      choose x = resolve (Baseline "SaeOS" ps) (M.fromList [("a", a), ("b", x)])
      pick = M.singleton "system" "b"
  unless
    ( and
        [ isRight (choose a mempty mempty)
        , isLeft (choose b mempty mempty)
        , isRight (choose b pick pick)
        , isLeft (choose b pick (M.singleton "system" "a"))
        , isLeft (choose (b{revision = T.replicate 40 "b"}) pick pick)
        ]
    )
    (fail "conflict resolution")
  unless (not (dirty ["src"] "?? src/file\0?? .mess/config\0") && dirty ["src"] "?? src2/file\0" && dirty [] " M Makefile\0" && dirty [] "A  x\0") (fail "distribution status")
  Right cfg <- pure (loadConfig "(yolo (format 1)(suite \"x\" (command \"make\")))")
  let makePlan n c = do
        let baseline = Baseline "SaeOS" ps
            cs = M.singleton n c
        resolved <- resolve baseline cs mempty mempty
        pure (buildPlan cfg (Distribution Nothing Nothing ["unknown"]) baseline (S.singleton n) cs [n] resolved)
  Right sample <- pure (makePlan "a" a)
  unless
    ( digest "execution" (object ["b" .= (2 :: Int), "a" .= (1 :: Int)]) == "cc415b59b649ea4d92b35dac84f119cb1a02ea8e972f0d0c12e02426083e1b70"
        && eitherDecodeStrict' (canonical (document sample)) == Right (document sample)
    )
    (fail "canonical plan")
  check $ \n -> case makePlan ("x" <> T.pack (show (n :: Int))) a of
    Right other -> planHash sample /= planHash other && executionHash sample == executionHash other
    _ -> False
  check $ \n -> case makePlan "a" (a{source = "https://example.org/x" <> T.pack (show (n :: Int))}) of
    Right other -> planHash sample /= planHash other && executionHash sample /= executionHash other
    _ -> False
  let ring = M.fromList [("a", node mempty (S.singleton "b")), ("b", node mempty (S.singleton "c")), ("c", node mempty (S.singleton "a"))]
  unless (select ring (S.singleton "c") == Right ["a", "b", "c"]) (fail "legal test cycle")
  unless (all (not . validRemote) ["file:///repo", "ssh://a:b@host/repo", "https://host:99999/path", "https://host/x#frag", "https://host/x?q", "https://host/"]) (fail "forbidden remote")
  let project = ps M.! "system"
  unless (all (\s -> not (validSelector project{selector = s})) ["HEAD", "-x", "x..y", "x.lock", "x@{y", "x//y"]) (fail "bad selector")
  let revised = makePlan "a" a{revision = T.replicate 40 "b"}
  unless (either (const False) (\r -> planHash sample /= planHash r && executionHash sample /= executionHash r) revised) (fail "revision digest")
  let raw = canonical (document sample)
  unless (isRight (decodePlan raw) && isLeft (decodePlan ("{\"schema\":1," <> B.tail raw)) && isLeft (decodePlan (B.init raw))) (fail "saved plan")
  Right bad <- pure (makePlan "a" a{requires = S.singleton "unknown"})
  unless (isLeft (decodePlan (canonical (document bad)))) (fail "rehashed invalid graph")
