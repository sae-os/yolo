module Yolo.Plan (Plan, document, planHash, executionHash, buildPlan, canonical, digest) where

import qualified Crypto.Hash.SHA256 as SHA
import Data.Aeson
import qualified Data.Aeson.KeyMap as K
import qualified Data.ByteString as B
import qualified Data.ByteString.Lazy as L
import Data.Foldable (toList)
import qualified Data.Map.Strict as M
import qualified Data.Set as S
import Text.Printf (printf)
import Yolo.Baseline
import Yolo.Changes
import Yolo.Distribution
import Yolo.Resolve
import Yolo.Validate

data Plan = Plan {document :: Value, planHash, executionHash :: String}

canonical :: Value -> B.ByteString
canonical (Object o) = "{" <> B.intercalate "," [L.toStrict (encode k) <> ":" <> canonical v | (k, v) <- K.toAscList o] <> "}"
canonical (Array a) = "[" <> B.intercalate "," (map canonical (toList a)) <> "]"
canonical x = L.toStrict (encode x)

digest :: B.ByteString -> Value -> String
digest domain value = concatMap (printf "%02x") (B.unpack (SHA.hash ("yolo:" <> domain <> ":1\n" <> canonical value)))

buildPlan :: Config -> Distribution -> Baseline -> S.Set Id -> Changes -> [Id] -> M.Map Id Effective -> Plan
buildPlan config dist (Baseline workspace _) roots cs order effective = Plan full ph eh
 where
  project e = let p = original e in object ["id" .= pid p, "path" .= path p, "parent" .= parent p, "remote" .= url e, "commit" .= commit e]
  suite s = let cmd = suiteCommand s in object ["name" .= unName (suiteName s), "executable" .= unExecutable (executable cmd), "arguments" .= arguments cmd]
  distribution = object ["workspace" .= workspace, "remote" .= originUrl dist, "commit" .= headCommit dist]
  execution = object ["distribution" .= distribution, "object_format" .= String "sha1", "projects" .= map project (M.elems effective), "suites" .= map suite (toList (configSuites config))]
  locked e = let p = original e in object ["remote" .= remote p, "commit" .= pin p, "selector" .= object ["kind" .= kind p, "value" .= selector p]]
  change c = object ["project" .= target c, "remote" .= source c, "commit" .= revision c, "depends_on" .= requires c, "test_with" .= peers c]
  resolution (n, how) = object ["change" .= n, "via" .= how]
  fields = ["schema" .= (1 :: Int), "execution" .= execution, "baseline" .= M.map locked effective, "changes" .= M.map change cs, "roots" .= roots, "order" .= order, "resolutions" .= M.mapMaybe (fmap resolution . decision) effective, "reproducible" .= null (reasons dist), "reasons" .= reasons dist]
  eh = digest "execution" execution
  ph = digest "plan" (object fields)
  full = object (["execution_sha256" .= eh, "plan_sha256" .= ph] ++ fields)
