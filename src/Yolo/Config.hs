module Yolo.Config (decode, Inputs (..)) where

import Data.Char (isControl)
import Data.List (nub, partition)
import Data.List.NonEmpty (NonEmpty (..))
import qualified Data.Text as T
import Yolo.Diagnostic
import Yolo.Sexp
import Yolo.Suite

data Inputs = Inputs {includes, excludes :: [FilePath]} deriving (Show, Eq)
decode :: Sexp -> Either Diagnostic (Inputs, NonEmpty Declaration)
decode (Sexp root node) = case node of
  List (Sexp _ (Atom "yolo") : forms) -> case forms of
    Sexp _ (List [Sexp _ (Atom "format"), Sexp _ (Atom "1")]) : rest -> do
      let (rules, decls) = partition isRule rest
      paths <- case rules of
        [] -> pure (Inputs [] [])
        [Sexp s (List (_ : items))] -> do
          pairs <- traverse entry items
          let names = map snd pairs
          if null names || length names /= length (nub names) then Left (at s "E112" "empty or duplicate inputs") else pure (Inputs [p | (True, p) <- pairs] [p | (False, p) <- pairs])
        _ -> Left (at root "E112" "duplicate inputs")
      case decls of
        [] -> Left (at root "E103" "expected at least one suite")
        x : xs -> (,) paths <$> ((:|) <$> suite x <*> traverse suite xs)
    Sexp s (List (Sexp _ (Atom "format") : _)) : _ -> Left (at s "E102" "expected (format 1)")
    _ -> Left (at root "E101" "missing initial (format 1)")
  _ -> Left (at root "E100" "expected a yolo configuration")
 where
  suite (Sexp s form) = case form of
    List (Sexp _ (Atom "format") : _) -> Left (at s "E104" "duplicate format")
    List (Sexp _ (Atom "suite") : Sexp ns (Quoted name) : fields) -> case fields of
      [Sexp _ (List (Sexp _ (Atom "command") : Sexp es (Quoted exe) : args))] ->
        Declaration ns name es exe <$> traverse argument args
      [Sexp cs (List (Sexp _ (Atom "command") : _))] -> Left (at cs "E108" "expected a quoted executable")
      [] -> Left (at s "E106" "missing command")
      Sexp _ (List (Sexp _ (Atom "command") : _)) : Sexp extra (List (Sexp _ (Atom "command") : _)) : _ ->
        Left (at extra "E107" "duplicate command")
      _ -> Left (at s "E109" "expected only a command field")
    List (Sexp _ (Atom "suite") : _) -> Left (at s "E105" "expected a quoted suite identifier")
    _ -> Left (at s "E110" "unknown configuration declaration")
  argument (Sexp _ (Quoted t)) = Right t
  argument (Sexp s _) = Left (at s "E111" "expected a quoted argument")
  isRule (Sexp _ (List (Sexp _ (Atom "inputs") : _))) = True
  isRule _ = False
  entry (Sexp s form) = case form of
    List [Sexp _ (Atom k), Sexp _ (Quoted p)]
      | elem k ["include", "exclude"], not (T.any (\c -> isControl c || elem c ("\\*?[]" :: String)) p), all (\x -> notElem (T.toLower x) ["", ".", "..", ".git", ".mess"]) (T.splitOn "/" p) -> Right (k == "include", T.unpack p)
    _ -> Left (at s "E113" "expected include or exclude with a safe relative path")
