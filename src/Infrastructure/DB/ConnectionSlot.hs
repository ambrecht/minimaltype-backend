{-# LANGUAGE OverloadedStrings #-}

-- One reconnectable connection per dedicated role. This is intentionally
-- not a pool: no queue, no concurrent sharing, no automatic operation replay.
module Infrastructure.DB.ConnectionSlot
  ( DatabaseSlot,
    withDatabaseSlot,
    tryUseConnection,
    checkConnection,
  )
where

import Control.Concurrent.MVar
import Control.Exception (Handler (..), bracket, bracketOnError, catches, finally, mask, onException)
import Control.Monad (unless)
import Database.PostgreSQL.Simple

data DatabaseSlot = DatabaseSlot (IO Connection) (MVar (Maybe Connection))

-- The caller's connector must own its cleanup if connection setup fails.
withDatabaseSlot :: IO Connection -> (DatabaseSlot -> IO a) -> IO a
withDatabaseSlot openConnection =
  bracket (DatabaseSlot openConnection <$> newMVar Nothing) closeAvailable
  where
    closeAvailable (DatabaseSlot _ slot) = takeMVar slot >>= mapM_ discardConnection

-- A failed/cancelled operation is never replayed. Discard its connection,
-- return the slot empty even if closing fails, and reconnect on a later
-- admitted request. A successfully rolled-back domain rejection is a value.
tryUseConnection :: DatabaseSlot -> (Connection -> IO a) -> IO (Maybe a)
tryUseConnection (DatabaseSlot openConnection slot) action = mask $ \restore -> do
  availability <- tryTakeMVar slot
  case availability of
    Nothing -> pure Nothing
    Just cached -> do
      connection <- case cached of
        Just existing -> pure existing
        Nothing ->
          -- Keep acquisition masked until ownership is established. The
          -- bracket still cleans up a failed/interruptible setup.
          bracketOnError openConnection discardConnection configureConnection
            `onException` putMVar slot Nothing
      result <-
        restore (checkConnection connection >> action connection)
          `onException` (discardConnection connection `finally` putMVar slot Nothing)
      putMVar slot (Just connection)
      pure (Just result)

-- Every newly opened connection gets the same bounded laboratory policy.
-- These are per-statement/lock/idle-in-transaction limits, not a network SLA.
configureConnection :: Connection -> IO Connection
configureConnection connection = do
  _ <- execute_ connection "SET statement_timeout = '4s'"
  _ <- execute_ connection "SET lock_timeout = '1s'"
  _ <- execute_ connection "SET idle_in_transaction_session_timeout = '5s'"
  pure connection

checkConnection :: Connection -> IO ()
checkConnection connection = do
  rows <- query_ connection "SELECT 1" :: IO [Only Int]
  unless (rows == [Only 1]) (ioError (userError "database probe failed"))

discardConnection :: Connection -> IO ()
discardConnection connection =
  close connection
    `catches` [ Handler (ignoreCloseFailure :: SqlError -> IO ()),
                Handler (ignoreCloseFailure :: IOError -> IO ())
              ]
  where
    ignoreCloseFailure :: failure -> IO ()
    ignoreCloseFailure _ = pure ()
