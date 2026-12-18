module Yolo.Suite (Declaration (..)) where

import Data.Text (Text)
import Yolo.Span

-- Keep both locations until validation has checked the name and executable.
data Declaration = Declaration
  { nameSpan :: Span
  , nameText :: Text
  , executableSpan :: Span
  , executableText :: Text
  , argumentTexts :: [Text]
  }
  deriving (Show, Eq)
