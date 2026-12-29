-- Transitional import path for callers; implementation now organized by feature.
module Infrastructure.DB.Archive
  ( ArchiveResult (..),
    archiveSession,
    loadOriginal,
    pullWindow,
  )
where

import Modules.Sync.PostgreSQL (pullWindow)
import Modules.Writing.PostgreSQL
