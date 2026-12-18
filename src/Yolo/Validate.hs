module Yolo.Validate (Config, configInputs, configSuites, configFormat, Suite, suiteName, suiteCommand, SuiteName, unName, Command, executable, arguments, Executable, unExecutable, loadConfig, validate) where

import Data.ByteString (ByteString)
import Data.Char (isAsciiLower, isControl, isSpace)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.List.NonEmpty as NE
import qualified Data.Map.Strict as M
import Data.Text (Text)
import qualified Data.Text as T
import Yolo.Config
import Yolo.Diagnostic
import Yolo.Parser
import Yolo.Suite

newtype SuiteName = SuiteName {unName :: Text} deriving (Eq, Ord, Show)
newtype Executable = Executable {unExecutable :: Text} deriving (Eq, Show)
data Command = Command {executable :: Executable, arguments :: [Text]} deriving (Eq, Show)
data Suite = Suite {suiteName :: SuiteName, suiteCommand :: Command} deriving (Eq, Show)
data Config = Config {configFormat :: Int, configInputs :: Inputs, configSuites :: NonEmpty Suite} deriving (Eq, Show)

loadConfig :: ByteString -> Either (NonEmpty Diagnostic) Config
loadConfig input = case parse input >>= decode of
  Left d -> Left (d :| [])
  Right (paths, ds) -> (\cfg -> cfg{configInputs = paths}) <$> validate ds

validate :: NonEmpty Declaration -> Either (NonEmpty Diagnostic) Config
validate ds = case inspect M.empty (NE.toList ds) of
  e : es -> Left (e :| es)
  [] -> Right (Config 1 (Inputs [] []) (fmap convert ds))
 where
  convert d = Suite (SuiteName (nameText d)) (Command (Executable (executableText d)) (argumentTexts d))
  inspect _ [] = []
  inspect seen (d : rest) =
    let n = nameText d
        ns = nameSpan d
        exe = executableText d
        valid = case T.uncons n of
          Just (c, t) -> isAsciiLower c && T.all (\x -> isAsciiLower x || (x >= '0' && x <= '9') || T.any (== x) "._-") t
          Nothing -> False
        nameErrors = case M.lookup n seen of
          _ | not valid -> [at ns "E200" "expected a suite name matching [a-z][a-z0-9._-]*"]
          Just first -> [(at ns "E201" ("duplicate suite identifier '" ++ T.unpack n ++ "'")){related = [(first, "first declared here")], hint = Just "choose a unique suite identifier"}]
          Nothing -> []
        exeErrors = [at (executableSpan d) "E202" "expected a nonblank executable without control characters" | T.all isSpace exe || T.any isControl exe]
     in nameErrors ++ exeErrors ++ inspect (M.insertWith (\_ old -> old) n ns seen) rest
