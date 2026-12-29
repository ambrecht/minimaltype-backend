# ALPHA-01 · Hosted identity and runtime

Ausgangscommit: `6328e183580f0060fcc1eb06a98ebf779ec2fffb`.
Arbeitszweig: `genesis/alpha-01`. Production unverändert.

## Umsetzung

- Separater ausführbarer Haskell-Runtime `minimaltype-alpha`: keine
  synthetische Zustellung, keine Magic-Link-Route, kein Fixture-Account.
  Fail-closed bei fehlenden/geteilten Secrets, falscher Datenbank, falscher
  Rolle oder fehlendem aktiven Eigentümer.
- Authentifizierte BFF-Grenze unabhängig von Browser/Transport: exakt
  autorisierter Host und konstante Service-Key-Prüfung vor jeder Route,
  separate Benutzerberechtigung pro privater Operation. Keine erfundene
  Loopback-Peer-Information. TLS/Passkey-Kryptographie im BFF/Ingress.
- Migration 011: dedizierte Alpha-Rollen und nicht anmeldbarer Definer,
  einmaliger Betreiber-Bootstrap (Hash), persistierte Hash-Challenges,
  exakt ein Eigentümer/eine Credential, getrennte Herkunft der Hosted-Tokens,
  atomare Credential-/Session-Ausstellung und Vergleich der Signaturzähler.
- Bestehende Archivierung, Idempotenz, Originalintegrität, Sync, Logout,
  RLS und Entitlement-Grenzen wiederverwendet. Kleinere Hosted-Wire-Limits
  (3.700.000 Byte Upload, 3.800.000 Byte Snapshot) ohne Textkürzung.
- Versionierter [interner Vertrag](../contracts/docs/alpha-hosted-identity.md),
  eigene Tests des realen Laufzeiteinstiegs. Keine Änderungen an der
  freigegebenen öffentlichen v1-Schemaform, am lokalen WRITE oder an früheren
  Migrationsdateien. Migration 011 ist additiv.

## Evidenz — isoliertes natives Linux-amd64-Labor

Toolchain: Debian 13, manifest-pinned GHC 9.6.6 / PostgreSQL 17.12;
Ormolu 0.7.2.0. Ausgeführt:

- `bash scripts/check-haskell-format.sh check` und
  `bash scripts/check-source.sh`: bestanden inklusive `-Wall -Wcompat
  -Wincomplete-patterns -Werror` und negativer Konstruktor-/Transaktionsprobe.
- `bash scripts/run-native-lab.sh --randomize --seed 731711`: 52
  Hspec-Beispiele bestanden, 300 Property-Fälle, vollständige bisherige
  HTTP-/Sync-/Ressourcen-/Security-Regression. 11 Migrationen;
  27 Tabellen mit exakten Zeilenfingerprints, DDL, ACLs und Rollen
  wiederhergestellt, absichtlich beschädigtes Backup abgelehnt.
- `python3 contracts/contract-tests/test_schemas.py`: 9/9 bestanden.
- `python3 test/mvp-instance.py`: alle drei Lifecycle-/Parallelisierungsgruppen bestanden.
- Adapter: Prettier, TypeScript und 16/16 Contract-Adapter-Tests bestanden.
- `scripts/test-hosted-alpha.sh <built-hosted-executable> +RTS -N1 -M256m -RTS`:
  echte, neu initialisierte PostgreSQL-Instanz mit SCRAM-Authentifizierung
  der zwei Runtime-Rollen, echter Warp-HTTP-Prozess. Geprüft: falscher
  Service-Key/Host/Origin; fehlender/fremder und gleich-kontiger früherer
  Magic-Link-Token; verbotene SQL-Rechte und alte Login-Routen; einmalige
  Registrierung, doppelter JSON-Key im Credential, Bootstrap-Replay;
  abgelaufene Challenge, Zähler-Replay, zwei konkurrierende Datenbank-
  Transaktionen mit exakt einer erfolgreichen Counter-Aktualisierung;
  unabhängiger SHA-256-Abruf und identisches Receipt (inklusive Unicode,
  CRLF und NUL); zwei 2-Mio.-Zeichen-Originale über begrenzte Snapshotseiten;
  Oversize 413 vor Body-Lesen; Widerruf, sauberer Neustart und persistente
  Archive; Rate-Limit und Wiederaufnahme; explizite Offline-Wiederherstellung
  mit neuer Credential und gleichbleibendem Eigentümer/Archiv.
- Reproduzierter Fehler: PostgreSQL-RegEx-Quantor über 255 schlug im
  Registrierungspfad fehl; Format- und Längen-Constraints korrigiert.
  Der exakte DDL-Restore-Vergleich deckte anschließend eine PostgreSQL-
  Parser-Klammerungsdifferenz für kombinierte CHECKs auf; die äquivalenten
  Prüfungen wurden einzeln formuliert, ohne das Prüfgate abzuschwächen.

Die HTTP-Backendprüfung nutzt synthetisch attestierte Credentials an der
vertrauenswürdigen BFF-Schnittstelle. Sie ist kein Nachweis echter WebAuthn-
Signaturprüfung. Dafür sind separate tatsächliche Browser/BFF-Tests und
TLS-Proxy-Tests nötig. Die native Toolchain ersetzt nicht GHC 9.10.3;
der Ziel-Stack-Job und der Release-Container-Build werden auf dem exakten
GitHub-Abschlusscommit geprüft. Physische Geräte und die tatsächliche
Produktionsmaschine wurden bewusst nicht getestet.

## Code Quality Guide – Definition of Done

- [x] Vertrag, AGENTS und Quality Guide vollständig gelesen; konkreter
      Ausgangscommit, Module und bestehende Infrastruktur identifiziert.
- [x] Benannte, typisierte Verarbeitungsschritte; enge Modulgrenzen,
      explizite Effekte und erwartete Fehler; keine zusätzliche generische
      Infrastruktur.
- [x] Bewährte Transaktions- und Autorisierungslogik erhalten; unveränderliche
      Originale, keine Cloud-Abhängigkeit in WRITE.
- [x] Additive Migration und eigener interner Vertrag; Sicherheits-,
      Datenschutz-, Nebenläufigkeits-, Regression- und Restore-Nachweise.
- [x] Native Build-/Formatter-/Compiler-/Contract-Tests ausführbar und
      tatsächlich ausgeführt, Begrenzungen und offene Gates benannt.
- [x] Keine privaten Daten, echten Benutzerkonten/Secrets, Build-Artefakte
      oder unfreigegebenen Produktionsänderungen.
- [ ] Ziel-Stack, Release-Artefakt, Browser-WebAuthn- und reale
      Eigentümer-/Geräteabnahme: separate Abschlussgates.

## Grenzen

Initial nur eine registrierte Owner-Credential. Plattform-synchronisierte
Passkeys können weitere Geräte abdecken; mehrere unabhängig verwaltete
Credentials sind nicht implementiert. Die Offline-Recovery ersetzt die
Credential und widerruft alte Sitzungen; sie benötigt bestätigte Sicherung
und einen expliziten Operator-Schritt. Kein automatischer Fallback.

Der Service-Key ist eine privilegierte Identitätsattestierungs-Grenze
zwischen festem BFF und Haskell, kein Ersatz für reale Passkey-Verifikation.
Kompromittierter BFF/Key ist eine kritische Trust-Boundary-Verletzung.
BFF-Origin/RP-ID/Cookie/CSRF, TLS-Zertifikatsprüfung sowie Schutz der
Secrets und Ingress-Konfiguration bleiben verbindliche Freigabeprüfungen.

Kein Last- oder Produktionskapazitätsnachweis für den gemeinsam genutzten
2-GB-Server. Native Integration lief mit 256 MiB Haskell-Heap-Grenze;
tatsächliche Ressourcennutzung und Freigabe des isolierten
Deployment-Kandidats sind gesondert zu prüfen. Ausstellungsrate und
Challenge-Menge sind beschränkt; langfristige Auth-Artifact-Bereinigung
und Betriebsüberwachung gehören in die nachfolgende Betriebsabnahme.
