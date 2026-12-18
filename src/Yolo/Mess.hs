{-# LANGUAGE ScopedTypeVariables #-}

module Yolo.Mess (validateLock, listing) where

import Control.Concurrent (forkFinally, killThread, newEmptyMVar, putMVar, takeMVar)
import Control.Exception (IOException, finally, try)
import Data.Aeson (FromJSON (..), eitherDecodeStrict', withObject, (.:), (.:?))
import qualified Data.ByteString as B
import Data.Char (isControl)
import Data.List (intercalate)
import System.Exit (ExitCode (..))
import System.IO (hClose)
import System.Process
import Yolo.Diagnostic

data Reply = Reply Int String Bool Bool (Maybe String) (Maybe Integer) (Maybe Integer) [Issue]
data Issue = Issue String String (Maybe FilePath) (Maybe Int) (Maybe Int)
instance FromJSON Reply where
  parseJSON = withObject "MESS response" $ \o -> Reply <$> o .: "schema" <*> o .: "command" <*> o .: "locked" <*> o .: "success" <*> o .: "workspace" <*> o .: "projects" <*> o .: "pins" <*> o .: "errors"
instance FromJSON Issue where
  parseJSON = withObject "MESS error" $ \o -> Issue <$> o .: "code" <*> o .: "message" <*> o .:? "file" <*> o .:? "line" <*> o .:? "column"

type Result = Either (Int, Diagnostic) String
failure :: String -> String -> Either (Int, Diagnostic) a
failure c m = Left (4, problem c m)

validateLock :: FilePath -> IO Result
validateLock = request "validate" 1 interpret

listing :: FilePath -> IO (Either (Int, Diagnostic) B.ByteString)
listing = request "list" 32 (\status bytes -> if status == ExitSuccess then Right bytes else firstError status bytes)
 where
  firstError status bytes = case eitherDecodeStrict' bytes of
    Right (ListFailure issues) | ExitFailure n <- status, n >= 1 && n <= 5, not (null issues) -> Left (min n 4, problem "E404" (intercalate "; " (map describe issues)))
    _ -> failure "E403" "unexpected listing"

newtype ListFailure = ListFailure [Issue]
instance FromJSON ListFailure where
  parseJSON = withObject "listing failure" $ \o -> do
    schema <- o .: "schema"
    command <- o .: "command"
    ok <- o .: "success"
    locked <- o .: "locked"
    if schema == (1 :: Int) && command == ("list" :: String) && not ok && locked then ListFailure <$> o .: "errors" else fail "invalid error response"

request :: String -> Int -> (ExitCode -> B.ByteString -> Either (Int, Diagnostic) a) -> FilePath -> IO (Either (Int, Diagnostic) a)
request name mib handle file = do
  result <- try $ withCreateProcess command $ \_ mout merr ph -> case (mout, merr) of
    (Just out, Just err) -> do
      -- Drain both pipes concurrently. Close saturated pipes instead of retaining
      -- arbitrarily large output from a broken or incompatible executable.
      let limit = 1024 * 1024
          capture size h = B.hGet h (size + 1) `finally` hClose h
      done <- newEmptyMVar
      tid <- forkFinally (capture limit err) (putMVar done)
      ( do
          bytes <- capture (mib * limit) out
          errors <- takeMVar done
          status <- waitForProcess ph
          pure $ case errors of
            Left _ -> failure "E400" "failed reading MESS diagnostics"
            Right stderrBytes
              | B.length stderrBytes > limit -> failure "E401" "MESS output exceeds 1 MiB"
              | B.length bytes > mib * limit -> failure "E401" ("MESS output exceeds " ++ show mib ++ " MiB")
              | ExitFailure n <- status, n < 0 -> failure "E402" "MESS terminated by signal"
              | otherwise -> handle status bytes
        )
        `finally` killThread tid
    _ -> pure (failure "E400" "missing MESS output pipes")
  pure $ case result of
    Left (_ :: IOException) -> failure "E400" "cannot run mess, check that MESS is on PATH"
    Right answer -> answer
 where
  command = (proc "mess" [name, "--locked", "--json", "--manifest", file]){std_in = NoStream, std_out = CreatePipe, std_err = CreatePipe}

interpret :: ExitCode -> B.ByteString -> Result
interpret status bytes = case eitherDecodeStrict' bytes of
  Right (Reply 1 "validate" True True (Just workspace) (Just projects) (Just pins) [])
    | status == ExitSuccess && projects > 0 && projects == pins && not (null workspace) && not (any isControl workspace) ->
        let plural = if pins == 1 then "" else "s"
         in Right ("Distribution: " ++ workspace ++ "\nLockfile valid. " ++ show projects ++ " project" ++ plural ++ ", " ++ show pins ++ " pin" ++ plural ++ ".")
  Right (Reply 1 "validate" True False _ Nothing Nothing issues)
    | ExitFailure n <- status
    , n >= 1 && n <= 5
    , not (null issues) ->
        Left (min n 4, problem "E404" (intercalate "; " (map describe issues)))
  _ -> failure "E403" "invalid or incompatible MESS validation response"

describe :: Issue -> String
describe (Issue c msg path l col) =
  let loc = case (path, l, col) of
        (Just f, Just i, Just j) -> f ++ ":" ++ show i ++ ":" ++ show j ++ ": "
        _ -> ""
   in map (\ch -> if isControl ch then ' ' else ch) (loc ++ c ++ ": " ++ msg)
