module Modules.Sync.Domain (Change (..), Window (..), validateWindow, nextPosition) where

import Core.Types (SessionId)
import Data.Int (Int64)
import qualified Data.List as List

data Change = Change
  { sequenceNumber :: Int64,
    changeSession :: SessionId
  }
  deriving (Eq, Show)

data Window = Window
  { afterSequence :: Int64,
    highWater :: Int64,
    changes :: [Change],
    hasMore :: Bool
  }
  deriving (Eq, Show)

validateWindow :: Window -> Bool
validateWindow window
  | afterSequence window < 0 = False
  | highWater window < afterSequence window = False
  | length (changes window) > 500 = False
  | not (isContiguous (afterSequence window) (changes window)) = False
  | finalSequence > highWater window = False
  | hasMore window /= (finalSequence < highWater window) = False
  | hasMore window && null (changes window) = False
  | otherwise = True
  where
    finalSequence = lastSequenceInWindow window

isContiguous :: Int64 -> [Change] -> Bool
isContiguous _ [] = True
isContiguous previousSequence (change : remaining) =
  previousSequence < maxBound
    && sequenceNumber change == previousSequence + 1
    && isContiguous (sequenceNumber change) remaining

lastSequenceInWindow :: Window -> Int64
lastSequenceInWindow window =
  List.foldl' (\_ change -> sequenceNumber change) (afterSequence window) (changes window)

nextPosition :: Window -> Maybe Int64
nextPosition window
  | validateWindow window = Just (lastSequenceInWindow window)
  | otherwise = Nothing
