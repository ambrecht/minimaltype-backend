module Modules.Sync.Domain (Change (..), Window (..), validateWindow, nextPosition) where

import Core.Types (SessionId)
import Data.Int (Int64)

data Change = Change {sequenceNumber :: Int64, changeSession :: SessionId} deriving (Eq, Show)

data Window = Window {afterSequence :: Int64, highWater :: Int64, changes :: [Change], hasMore :: Bool} deriving (Eq, Show)

validateWindow :: Window -> Bool
validateWindow (Window a h cs more) = a >= 0 && h >= a && length cs <= 500 && contiguous a cs && end <= h && more == (end < h) && (not more || not (null cs))
  where
    end = foldl (\_ c -> sequenceNumber c) a cs
    contiguous _ [] = True
    contiguous p (c : rest) = p < maxBound && sequenceNumber c == p + 1 && contiguous (sequenceNumber c) rest

nextPosition :: Window -> Maybe Int64
nextPosition w
  | validateWindow w = Just (foldl (\_ c -> sequenceNumber c) (afterSequence w) (changes w))
  | otherwise = Nothing
