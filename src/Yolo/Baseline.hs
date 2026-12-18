module Yolo.Baseline where

import Control.Monad (unless)
import Data.Aeson
import Data.Char
import qualified Data.Map.Strict as M
import Data.Text (Text)
import qualified Data.Text as T
import Text.Read (readMaybe)

type Id = Text
data Project = Project {pid, path, remote, kind, selector, pin :: Text, parent :: Maybe Text} deriving (Show, Eq)
data Baseline = Baseline Text (M.Map Id Project) deriving (Show, Eq)

validPin :: Text -> Bool
validPin s = T.length s == 40 && T.all (\c -> isDigit c || (c >= 'a' && c <= 'f')) s
portable :: Char -> Bool
portable c = isAsciiLower c || isAsciiUpper c || isDigit c || T.any (== c) "._-"
validId :: Text -> Bool
validId t = maybe False (isAsciiLower . fst) (T.uncons t) && T.all (\c -> portable c && not (isAsciiUpper c)) t

validRemote :: Text -> Bool
validRemote url =
  (ssh || "https://" `T.isPrefixOf` url)
    && T.all (\c -> not (isControl c || c == ' ' || T.any (== c) "?#\\")) url
    && T.any (/= '/') repo
    && userOk
    && all label (T.splitOn "." host)
    && portOk
 where
  ssh = T.isPrefixOf "ssh://" url
  (auth, repo) = T.breakOn "/" (T.drop (if ssh then 6 else 8) url)
  (userOk, server) = case T.splitOn "@" auth of
    [u, h] -> (ssh && not (T.null u) && T.all portable u, h)
    [h] -> (True, h)
    _ -> (False, "")
  (host, port) = T.breakOn ":" server
  portOk = T.null port || (T.all isDigit (T.drop 1 port) && maybe False (\n -> n > 0 && n <= 65535) (readMaybe (T.unpack (T.drop 1 port)) :: Maybe Integer))
  label s = not (T.null s || T.isPrefixOf "-" s || T.isSuffixOf "-" s) && T.all (\c -> portable c && c /= '_') s

instance FromJSON Project where
  parseJSON = withObject "project" $ \o -> do
    sel <- o .: "selector"
    p <- Project <$> o .: "id" <*> o .: "path" <*> o .: "remote" <*> sel .: "kind" <*> sel .: "value" <*> o .: "commit" <*> o .: "parent"
    let part t = not (T.toLower t `elem` ["", ".", "..", ".git", ".mess"]) && T.all portable t
    unless
      ( validId (pid p)
          && validRemote (remote p)
          && validPin (pin p)
          && all part (T.splitOn "/" (path p))
          && not (T.null (selector p))
          && validSelector p
      )
      (fail "invalid project")
    pure p

instance FromJSON Baseline where
  parseJSON = withObject "locked listing" $ \o -> do
    schema <- o .: "schema"
    cmd <- o .: "command"
    fmt <- o .: "object_format"
    ok <- o .: "success"
    locked <- o .: "locked"
    errors <- o .: "errors"
    ws <- o .: "workspace"
    ps <- o .: "projects"
    let index = M.fromList [(pid p, p) | p <- ps]
        paths = M.fromList [(T.toLower (path p), p) | p <- ps]
        ancestor t = case T.breakOnEnd "/" t of
          ("", _) -> Nothing
          (prefix, _) ->
            let k = T.dropEnd 1 prefix
             in case M.lookup (T.toLower k) paths of
                  Nothing -> ancestor k
                  Just p -> Just (pid p, path p == k)
        consistent p = ancestor (path p) == fmap (\k -> (k, True)) (parent p)
    unless (schema == (1 :: Int) && cmd == ("list" :: Text) && fmt == ("sha1" :: Text) && ok && locked && null (errors :: [Value]) && not (T.null (T.strip ws) || T.any isControl ws) && not (null ps) && M.size index == length ps && M.size paths == length ps && all consistent ps) (fail "invalid locked listing")
    pure (Baseline ws index)

validSelector :: Project -> Bool
validSelector p
  | kind p == "commit" = selector p == pin p
  | otherwise =
      (kind p == "tag" || (kind p == "branch" && ref /= "HEAD"))
        && not (T.isPrefixOf "-" ref || T.isSuffixOf "." ref || T.isInfixOf ".." ref || T.isInfixOf "@{" ref)
        && T.all (\c -> c > ' ' && c /= '\DEL' && not (T.any (== c) "~^:?*[\\")) ref
        && all (\x -> not (T.null x || T.isPrefixOf "." x || T.isSuffixOf ".lock" x)) (T.splitOn "/" ref)
 where
  ref = selector p
