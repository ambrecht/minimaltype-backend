{-# LANGUAGE OverloadedStrings #-}

-- Actual narrow role and Haskell-generated challenge/bearer integration.
-- Inert credential bytes and trusted-result flags are not WebAuthn proofs.
module ProductionEntrySpec (productionEntrySpec) where

import Control.Monad (forM_, void)
import Core.Types
import Crypto.Hash (Digest, SHA256, hash)
import qualified Data.ByteArray as BA
import Data.ByteArray.Encoding (Base (Base64URLUnpadded), convertToBase)
import qualified Data.ByteString as B
import Data.Int (Int64)
import Data.Maybe (fromJust, isNothing)
import qualified Data.Set as Set
import qualified Data.Text as T
import qualified Data.Text.Encoding as TE
import Database.PostgreSQL.Simple
import Infrastructure.DB.Archive
import Modules.Identity.Context
import Modules.Identity.ProductionEntry
import Modules.Writing.Domain (arSession)
import ProductionLabHarness
import Test.Hspec

encoded :: B.ByteString -> T.Text
encoded = TE.decodeUtf8 . convertToBase Base64URLUnpadded

ownerA, ownerB, ownerC :: AccountId
ownerA = fromJust (mkAccountId "00000000-0000-4000-8000-000000002101")
ownerB = fromJust (mkAccountId "00000000-0000-4000-8000-000000002102")
ownerC = fromJust (mkAccountId "00000000-0000-4000-8000-000000002103")

grantA, grantB, grantC :: OnboardingGrant
grantA = fromJust (mkOnboardingGrant (T.replicate 64 "G"))
grantB = fromJust (mkOnboardingGrant (T.replicate 64 "J"))
grantC = fromJust (mkOnboardingGrant (T.replicate 64 "K"))

bindingText, otherBindingText :: T.Text
bindingText = encoded (B.replicate 32 0)
otherBindingText = encoded (B.replicate 32 1)

binding, otherBinding :: BrowserBinding
binding = fromJust (mkBrowserBinding bindingText)
otherBinding = fromJust (mkBrowserBinding otherBindingText)

handleA, handleB, handleC :: UserHandle
handleA = fromJust (mkUserHandle (encoded (B.replicate 32 17)))
handleB = fromJust (mkUserHandle (encoded (B.replicate 32 34)))
handleC = fromJust (mkUserHandle (encoded (B.replicate 32 51)))

credentialA, credentialB, credentialC :: EntryCredentialId
credentialA = fromJust (mkEntryCredentialId (encoded (B.pack [33, 1])))
credentialB = fromJust (mkEntryCredentialId (encoded (B.pack [33, 2])))
credentialC = fromJust (mkEntryCredentialId (encoded (B.pack [33, 3])))

metadataA, metadataB, metadataC :: CredentialMetadata
metadataA = fromJust (mkCredentialMetadata "q80" (-7) 0 False False)
metadataB = fromJust (mkCredentialMetadata "q80" (-257) 0 True False)
metadataC = fromJust (mkCredentialMetadata "q80" (-7) 0 True False)

present :: Maybe a -> IO a
present Nothing = expectationFailure "expected isolated result" >> fail "result absent"
present (Just result) = pure result

absent :: IO (Maybe a) -> Expectation
absent action = action >>= \result -> shouldBe (isNothing result) True

registration :: UserHandle -> EntryCredentialId -> CredentialMetadata -> TrustedRegistration
registration handle credential metadata = fromJust (mkTrustedRegistration True handle credential metadata)

assertion :: EntryCredentialId -> UserHandle -> Int64 -> Int64 -> Bool -> Bool -> Bool -> TrustedAssertion
assertion credential handle previous next eligible previousState nextState =
  fromJust (mkTrustedAssertion True credential handle previous next eligible previousState eligible nextState)

assertMetadata :: CredentialMetadata -> Int -> Int64 -> Bool -> Bool -> Expectation
assertMetadata metadata algorithm counter eligible backupState = do
  shouldBe (metadataPublicKeyText metadata == "q80") True
  shouldBe (metadataAlgorithm metadata, metadataSignCount metadata, metadataBackupEligible metadata, metadataBackupState metadata) (algorithm, counter, eligible, backupState)

assertShape :: Spec
assertShape =
  it "validates exact canonical bounded entry shapes and explicit trusted UV result" $ do
    let bad32 = ["", T.replicate 42 "A", T.replicate 43 "A" <> "=", T.replicate 42 "A" <> "B", T.replicate 42 "A" <> " ", T.replicate 44 "A"]
    forM_ bad32 $ \value -> do
      shouldBe (isNothing (mkBrowserBinding value)) True
      shouldBe (isNothing (mkOnboardingChallenge value)) True
      shouldBe (isNothing (mkAuthenticationChallenge value)) True
      shouldBe (isNothing (mkUserHandle value)) True
    shouldBe (isNothing (mkBrowserBinding bindingText)) False
    shouldBe (isNothing (mkEntryCredentialId (encoded (B.replicate 1023 1)))) False
    shouldBe (isNothing (mkEntryCredentialId (encoded (B.replicate 1024 1)))) True
    shouldBe (isNothing (mkEntryCredentialId "AB")) True
    shouldBe (isNothing (mkOnboardingGrant (T.replicate 63 "G"))) True
    shouldBe (isNothing (mkOnboardingGrant (T.replicate 63 "G" <> "="))) True
    shouldBe (isNothing (mkCredentialMetadata (encoded (B.replicate 4096 1)) (-7) 4294967295 True True)) False
    shouldBe (isNothing (mkCredentialMetadata (encoded (B.replicate 4097 1)) (-7) 0 False False)) True
    forM_ [mkCredentialMetadata "q80" (-8) 0 False False, mkCredentialMetadata "q80" (-7) (-1) False False, mkCredentialMetadata "q80" (-7) 4294967296 False False, mkCredentialMetadata "q80" (-7) 0 False True] $ \result -> shouldBe (isNothing result) True
    shouldBe (isNothing (mkTrustedRegistration False handleA credentialA metadataA)) True
    shouldBe (isNothing (mkTrustedAssertion False credentialA handleA 0 0 False False False False)) True
    shouldBe (isNothing (mkTrustedAssertion True credentialA handleA 0 0 False False True False)) True
    shouldBe (isNothing (mkTrustedAssertion True credentialA handleA 0 0 False False False True)) True
    shouldBe (isNothing (mkTrustedAssertion True credentialA handleA 4294967296 0 False False False False)) True

-- Independent SQL recomputation of canonical decoded bytes/domain digest
-- (not the adapter's hash helper), exact purpose and selected browser binding.
assertTicket :: Connection -> T.Text -> T.Text -> T.Text -> T.Text -> Bool -> Expectation
assertTicket admin domain challenge browser purpose used = do
  counts <-
    query
      admin
      "SELECT count(*) FROM genesis.prod_ceremonies WHERE challenge_hash=sha256(convert_to(?,'UTF8')||decode('00','hex')||decode(translate(?,'-_','+/')||'=','base64')) AND browser_binding_hash=sha256(convert_to('minimaltype.prod.browser-binding.v1','UTF8')||decode('00','hex')||decode(translate(?,'-_','+/')||'=','base64')) AND purpose=? AND (used_at IS NOT NULL)=?"
      (domain, challenge, browser, purpose, used) ::
      IO [Only Int64]
  shouldBe counts [Only 1]

assertGrant :: Connection -> Connection -> Connection -> Connection -> AccountId -> ProductionGrant -> IO AccountContext
assertGrant admin bearer oldAuth alphaAuth owner grant = do
  shouldBe (grantAccount grant) owner
  -- Compare only boolean on failure, never print the raw token.
  let raw = grantBearerText grant
  shouldBe (T.length raw == 64) True
  shouldBe (isNothing (mkOnboardingGrant raw)) False
  actual <- authenticateProduction bearer raw >>= expectContext
  shouldBe (accountId actual, accountSessionExpiresAt actual) (owner, grantExpiresAt grant)
  absent (authenticate oldAuth raw)
  absent (authenticateHosted alphaAuth raw)
  -- Observe committed marker from a separate admin connection; independent
  -- SHA256 over canonical token text, send only digest even in test.
  rows <- query admin "SELECT count(*) FROM genesis.auth_sessions s JOIN genesis.prod_session_grants g USING(token_hash,owner_id) WHERE s.owner_id=? AND s.token_hash=? AND octet_length(s.token_hash)=32 AND s.expires_at=? AND s.revoked_at IS NULL" (accountUUID owner, Binary (BA.convert (hash (TE.encodeUtf8 raw) :: Digest SHA256) :: B.ByteString), grantExpiresAt grant) :: IO [Only Int64]
  shouldBe rows [Only 1]
  pure actual

assertOwnerState :: Connection -> AccountId -> (Int64, Int64, Int64, Int64) -> Expectation
assertOwnerState admin owner expected = do
  rows <- query admin "SELECT (SELECT count(*) FROM genesis.prod_credentials WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.auth_sessions WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.prod_session_grants WHERE owner_id=a.owner_id),(SELECT count(*) FROM genesis.prod_onboarding_grants WHERE owner_id=a.owner_id AND consumed_at IS NOT NULL) FROM genesis.accounts a WHERE owner_id=?" (Only (accountUUID owner)) :: IO [(Int64, Int64, Int64, Int64)]
  shouldBe rows [expected]

assertRoleDenials :: Connection -> Connection -> Connection -> IO ()
assertRoleDenials entry bearer app = do
  expectSqlState "42501" (query_ entry "SELECT token_hash FROM genesis.auth_sessions LIMIT 0" :: IO [Only B.ByteString])
  expectSqlState "42501" (query_ entry "SELECT public_key_cose FROM genesis.prod_credentials LIMIT 0" :: IO [Only B.ByteString])
  expectSqlState "42501" (query_ entry "SELECT genesis.prod_revoke_all_sessions(NULL,NULL,NULL)" :: IO [Only Int64])
  expectSqlState "42501" (authenticateProduction entry (T.replicate 64 "A"))
  expectSqlState "42501" (query_ entry "SELECT genesis.prod_context_token_valid(NULL)" :: IO [Only Bool])
  expectSqlState "42501" (query_ entry "SELECT original_utf8 FROM genesis.originals LIMIT 0" :: IO [Only B.ByteString])
  expectSqlState "42501" (execute_ entry "SET ROLE genesis_prod_identity_api")
  expectSqlState "42501" (issueAuthenticationChallenge bearer binding)
  expectSqlState "42501" (issueAuthenticationChallenge app binding)
  gucCleared entry
  gucCleared bearer
  gucCleared app

verifyEntryA :: Connection -> Connection -> Connection -> Connection -> Connection -> Connection -> IO [ProductionGrant]
verifyEntryA entry bearer app oldAuth alphaAuth admin = do
  absent (issueInitialChallenge entry (fromJust (mkOnboardingGrant (T.replicate 64 "Z"))) binding)
  starting <- issueInitialChallenge entry grantA binding >>= present
  another <- issueInitialChallenge entry grantA binding >>= present
  let challenge = initialChallenge starting
      rawChallenge = onboardingChallengeText challenge
  shouldBe (userHandleText (initialUserHandle starting) == userHandleText handleA) True
  shouldBe (rawChallenge /= onboardingChallengeText (initialChallenge another)) True
  assertTicket admin "minimaltype.prod.onboarding-challenge.v1" rawChallenge bindingText "register-onboard" False
  absent (completeTrustedRegistration entry grantA challenge otherBinding (registration handleA credentialA metadataA))
  absent (completeTrustedRegistration entry grantA challenge binding (registration handleB credentialA metadataA))
  assertOwnerState admin ownerA (0, 0, 0, 0)
  _ <- execute_ entry "SET default_transaction_isolation='repeatable read'"
  first <- completeTrustedRegistration entry grantA challenge binding (registration handleA credentialA metadataA) >>= present
  _ <- execute_ entry "RESET default_transaction_isolation"
  authenticatedContext <- assertGrant admin bearer oldAuth alphaAuth ownerA first
  assertTicket admin "minimaltype.prod.onboarding-challenge.v1" rawChallenge bindingText "register-onboard" True
  absent (completeTrustedRegistration entry grantA challenge binding (registration handleA credentialA metadataA))
  absent (completeTrustedRegistration entry grantA (initialChallenge another) binding (registration handleA credentialA metadataA))
  absent (issueInitialChallenge entry grantA binding)
  let original = request 240001 240001 "Synthetic Haskell entry bearer exact original"
  _ <- archiveSession app authenticatedContext ownerA original >>= expectRight
  -- Real explicit RC even connection default RR; 015 quota issue otherwise
  -- denies RR. The server chooses challenge, not caller.
  _ <- execute_ entry "SET default_transaction_isolation='repeatable read'"
  login <- issueAuthenticationChallenge entry binding >>= present
  _ <- execute_ entry "RESET default_transaction_isolation"
  stale <- issueAuthenticationChallenge entry binding >>= present
  shouldBe (authenticationChallengeText login /= authenticationChallengeText stale) True
  assertTicket admin "minimaltype.prod.authentication-challenge.v1" (authenticationChallengeText login) bindingText "authenticate" False
  forM_ [login, stale] $ \ticket -> lookupAuthenticationCredential entry ticket binding credentialA handleA >>= present >>= \metadata -> assertMetadata metadata (-7) 0 False False
  absent (lookupAuthenticationCredential entry login otherBinding credentialA handleA)
  absent (lookupAuthenticationCredential entry login binding credentialA handleB)
  absent (lookupAuthenticationCredential entry login binding credentialB handleA)
  absent (completeTrustedAuthentication entry login binding (assertion credentialA handleA 0 1 True False False))
  absent (completeTrustedAuthentication entry login otherBinding (assertion credentialA handleA 0 1 False False False))
  absent (completeTrustedAuthentication entry login binding (assertion credentialA handleB 0 1 False False False))
  second <- completeTrustedAuthentication entry login binding (assertion credentialA handleA 0 1 False False False) >>= present
  independentContext <- assertGrant admin bearer oldAuth alphaAuth ownerA second
  shouldReturn (loadOriginal app independentContext ownerA (arSession original)) (Right (Just (TE.encodeUtf8 "Synthetic Haskell entry bearer exact original")))
  absent (completeTrustedAuthentication entry login binding (assertion credentialA handleA 0 1 False False False))
  absent (completeTrustedAuthentication entry stale binding (assertion credentialA handleA 0 2 False False False))
  assertTicket admin "minimaltype.prod.authentication-challenge.v1" (authenticationChallengeText stale) bindingText "authenticate" False
  fresh <- issueAuthenticationChallenge entry binding >>= present
  lookupAuthenticationCredential entry fresh binding credentialA handleA >>= present >>= \metadata -> assertMetadata metadata (-7) 1 False False
  absent (completeTrustedAuthentication entry fresh binding (assertion credentialA handleA 1 1 False False False))
  assertTicket admin "minimaltype.prod.authentication-challenge.v1" (authenticationChallengeText fresh) bindingText "authenticate" False
  assertOwnerState admin ownerA (1, 2, 2, 1)
  pure [first, second]

verifyEntryB :: Connection -> Connection -> Connection -> Connection -> Connection -> IO [ProductionGrant]
verifyEntryB entry bearer oldAuth alphaAuth admin = do
  starting <- issueInitialChallenge entry grantB otherBinding >>= present
  let challenge = initialChallenge starting
  -- A live onboarding ticket is not a discoverable login ticket even when
  -- presented raw to the other canonical typed decoder.
  let wrongPurpose = fromJust (mkAuthenticationChallenge (onboardingChallengeText challenge))
  absent (lookupAuthenticationCredential entry wrongPurpose otherBinding credentialA handleA)
  live <- issueAuthenticationChallenge entry otherBinding >>= present
  lookupAuthenticationCredential entry live otherBinding credentialA handleA >>= present >>= \metadata -> assertMetadata metadata (-7) 1 False False
  let wrongRegistration = fromJust (mkOnboardingChallenge (authenticationChallengeText live))
  absent (completeTrustedRegistration entry grantB wrongRegistration otherBinding (registration handleB credentialB metadataB))
  -- Global credential ID collision must not consume this real ticket, then
  -- exact same valid ticket succeeds with the distinct user's credential.
  absent (completeTrustedRegistration entry grantB challenge otherBinding (registration handleB credentialA metadataB))
  assertOwnerState admin ownerB (0, 0, 0, 0)
  first <- completeTrustedRegistration entry grantB challenge otherBinding (registration handleB credentialB metadataB) >>= present
  void (assertGrant admin bearer oldAuth alphaAuth ownerB first)
  login <- issueAuthenticationChallenge entry otherBinding >>= present
  lookupAuthenticationCredential entry login otherBinding credentialB handleB >>= present >>= \metadata -> assertMetadata metadata (-257) 0 True False
  second <- completeTrustedAuthentication entry login otherBinding (assertion credentialB handleB 0 0 True False True) >>= present
  void (assertGrant admin bearer oldAuth alphaAuth ownerB second)
  newTicket <- issueAuthenticationChallenge entry otherBinding >>= present
  lookupAuthenticationCredential entry newTicket otherBinding credentialB handleB >>= present >>= \metadata -> assertMetadata metadata (-257) 0 True True
  absent (completeTrustedAuthentication entry newTicket otherBinding (assertion credentialB handleB 0 0 True False True))
  assertTicket admin "minimaltype.prod.authentication-challenge.v1" (authenticationChallengeText newTicket) otherBindingText "authenticate" False
  -- Guarded synthetic operator state transition after real positive lookup.
  -- No runtime revocation route is introduced; exact live credential state
  -- must still be rechecked by the SQL transition and bearer gate.
  withTransaction admin $ do
    _ <- query admin "SELECT owner_id::text FROM genesis.accounts WHERE owner_id=? FOR UPDATE" (Only (accountUUID ownerB)) :: IO [Only T.Text]
    _ <- execute admin "UPDATE genesis.prod_credentials SET revoked_at=clock_timestamp() WHERE owner_id=?" (Only (accountUUID ownerB))
    pure ()
  absent (lookupAuthenticationCredential entry newTicket otherBinding credentialB handleB)
  absent (completeTrustedAuthentication entry newTicket otherBinding (assertion credentialB handleB 0 0 True True True))
  absent (authenticateProduction bearer (grantBearerText second))
  assertTicket admin "minimaltype.prod.authentication-challenge.v1" (authenticationChallengeText newTicket) otherBindingText "authenticate" False
  assertOwnerState admin ownerB (1, 2, 2, 1)
  pure [first, second]

dropFault :: Connection -> IO ()
dropFault admin = void (execute_ admin "DROP TRIGGER lab_prod_entry_fail_marker ON genesis.prod_session_grants")

recreateFault :: Connection -> IO ()
recreateFault admin = void (execute_ admin "CREATE TRIGGER lab_prod_entry_fail_marker BEFORE INSERT ON genesis.prod_session_grants FOR EACH ROW EXECUTE FUNCTION public.prod_entry_lab_fail_marker()")

verifyEntryRollback :: Connection -> Connection -> Connection -> Connection -> Connection -> IO [ProductionGrant]
verifyEntryRollback entry bearer oldAuth alphaAuth admin = do
  starting <- issueInitialChallenge entry grantC binding >>= present
  let challenge = initialChallenge starting
  expectSqlState "P0001" (completeTrustedRegistration entry grantC challenge binding (registration handleC credentialC metadataC))
  assertOwnerState admin ownerC (0, 0, 0, 0)
  assertTicket admin "minimaltype.prod.onboarding-challenge.v1" (onboardingChallengeText challenge) bindingText "register-onboard" False
  dropFault admin
  first <- completeTrustedRegistration entry grantC challenge binding (registration handleC credentialC metadataC) >>= present
  void (assertGrant admin bearer oldAuth alphaAuth ownerC first)
  recreateFault admin
  login <- issueAuthenticationChallenge entry binding >>= present
  lookupAuthenticationCredential entry login binding credentialC handleC >>= present >>= \metadata -> assertMetadata metadata (-7) 0 True False
  expectSqlState "P0001" (completeTrustedAuthentication entry login binding (assertion credentialC handleC 0 1 True False True))
  assertOwnerState admin ownerC (1, 1, 1, 1)
  assertTicket admin "minimaltype.prod.authentication-challenge.v1" (authenticationChallengeText login) bindingText "authenticate" False
  lookupAuthenticationCredential entry login binding credentialC handleC >>= present >>= \metadata -> assertMetadata metadata (-7) 0 True False
  dropFault admin
  second <- completeTrustedAuthentication entry login binding (assertion credentialC handleC 0 1 True False True) >>= present
  void (assertGrant admin bearer oldAuth alphaAuth ownerC second)
  assertOwnerState admin ownerC (1, 2, 2, 1)
  gucCleared entry
  pure [first, second]

productionEntrySpec :: Spec
productionEntrySpec = describe "disabled production entry adapter" $ do
  assertShape
  it "uses committed server-generated challenges and grants with exact scoped role, CAS and actual marker rollback" $
    withRole "mt_context_prod_entry" $ \entry ->
      withRole "mt_context_prod_bearer" $ \bearer ->
        withRole "mt_context_prod_app" $ \app ->
          withRole "mt_auth" $ \oldAuth ->
            withRole "mt_context_alpha_auth" $ \alphaAuth ->
              withSyntheticAdmin $ \admin -> do
                assertRoleDenials entry bearer app
                a <- verifyEntryA entry bearer app oldAuth alphaAuth admin
                b <- verifyEntryB entry bearer oldAuth alphaAuth admin
                c <- verifyEntryRollback entry bearer oldAuth alphaAuth admin
                shouldBe (Set.size (Set.fromList (map grantBearerText (a ++ b ++ c)))) 6
                putStrLn "PASS typed production entry: generated canonical challenges/bearers, exact hash-only committed markers, purpose/handle/binding/UV/BE/CAS/replay/global collision denial, separate bearer read, narrow role and actual onboarding/auth marker rollback; trusted-result shape only, no cryptographic WebAuthn proof"
