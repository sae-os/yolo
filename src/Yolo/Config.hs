module Yolo.Config (decode) where

import Data.List.NonEmpty (NonEmpty (..))
import Yolo.Diagnostic
import Yolo.Sexp
import Yolo.Suite

decode :: Sexp -> Either Diagnostic (NonEmpty Declaration)
decode (Sexp root node) = case node of
  List (Sexp _ (Atom "yolo") : forms) -> case forms of
    Sexp _ (List [Sexp _ (Atom "format"), Sexp _ (Atom "1")]) : rest -> case rest of
      [] -> Left (at root "E103" "expected at least one suite")
      x : xs -> (:|) <$> suite x <*> traverse suite xs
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
