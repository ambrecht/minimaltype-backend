# minimalType — Code Quality & Evolution Guide

**Version:** 1.0  
**Status:** verbindlicher Engineering-Standard für Genesis  
**Geltungsbereich:** Haskell-Backend, PostgreSQL, HTTP/API-Verträge, TypeScript-Adapter, Tests, Migrationen, Infrastruktur und Dokumentation  
**Adressaten:** alle menschlichen Entwickler und alle Coding-Agenten, insbesondere Dot

> Write first. Everything else can wait.

## 1. Verbindlichkeit und Arbeitsweise

Diese Datei ist vor jeder Entwicklungsaufgabe, jedem Refactoring und jedem Code-Review vollständig zu lesen. Sie gilt für neue und geänderte Dateien in diesem Repository.

- **MUSS / DARF NICHT:** verbindliche Regel; Verletzungen blockieren die Abnahme.
- **SOLL:** begründete Standardentscheidung; Abweichungen sind im Review zu erläutern.
- **KANN:** situationsabhängige Option.

Bestehender Code ist nicht automatisch ein Qualitätsvorbild. Neue Änderungen MÜSSEN die betroffenen Stellen mindestens auf dem bisherigen Sicherheits- und Integritätsniveau halten und die Standards dieses Guides einhalten. Größere Altlasten werden als getrennte, priorisierte Arbeitspakete dokumentiert.

Der Guide berechtigt weder zu einem Deployment noch zu Änderungen an Produktionsdaten, Secrets, Infrastruktur oder bestehenden Benutzerkonten. Alle entsprechenden Freigaben gelten weiterhin.

Dot MUSS vor Beginn den aktuellen Commit, die betroffenen Module, den freigegebenen Vertrag und vorhandene Tests identifizieren. Bei Konflikten mit Produktinvarianten oder einem freigegebenen Vertrag MUSS der Konflikt offengelegt werden. Eine Ausnahme von einer Qualitätsregel benötigt eine nachvollziehbare Begründung; Sicherheits- und Datenintegritätsinvarianten dürfen dabei nicht aufgeweicht werden.

## 2. Qualitätsziel

minimalType ist ein langlebiges, lokal unabhängiges Schreibinstrument. Seine Produktstruktur entwickelt sich weiter. Das Backend MUSS Änderungen an Schreibmodi, Sessions, REFINE, Archiv, Synchronisation, LIVE, Authentifizierung und Geschäftsmodell ermöglichen.

Qualität bedeutet:

1. Fachliche Korrektheit und Schutz der Originaldaten.
2. Sicherheit und eindeutige Benutzerisolation.
3. Verständlichkeit für einen neu hinzukommenden Entwickler.
4. Kleine, kontrollierbare Auswirkungen zukünftiger Änderungen.
5. Reproduzierbare Tests und nachvollziehbare Architektur.
6. Messbare Zuverlässigkeit und Performance.

Datenintegrität und Sicherheit sind Mindestanforderungen, keine verrechenbaren Bewertungspunkte. Keine kosmetische Verbesserung rechtfertigt ihren Verlust.

## 3. Produktinvarianten

Diese Regeln sind unabhängig von der jeweiligen Implementierung verbindlich:

- WRITE funktioniert lokal und offline; Cloud, Auth, Billing und LIVE dürfen den Schreibfluss nicht blockieren.
- Jeder abgeschlossene Schreibakt bleibt eigenständig, auch bei identischem Text.
- Originaltexte bleiben bytegenau erhalten; keine implizite Normalisierung, Kürzung oder Korrektur.
- REFINE erzeugt gesonderte Arbeitsfassungen und Revisionen.
- Lokale numerische IDs und globale Identitäten besitzen eine explizite, persistente Zuordnung.
- Derselbe Speichervorgang muss sicher wiederholbar sein.
- Cloud-Synchronisation erfolgt freiwillig und kontogebunden.
- Private Inhalte werden nur für den jeweils autorisierten Zweck verarbeitet.
- LIVE veröffentlicht ausschließlich explizit freigegebene Inhalte; Ausfälle dürfen WRITE nicht beeinträchtigen.
- Lokale Originale bleiben auch bei Abmeldung, Netzwerkausfall oder Kündigung erhalten.
- Lesende, exportierende und schreibende Cloud-Berechtigungen besitzen eine ausdrücklich definierte Produktregel.
- Alle Änderungen an diesen Invarianten benötigen eine eigene Produktentscheidung.

## 4. Lesbarkeit ist eine funktionale Anforderung

Code MUSS so geschrieben werden, dass seine Absicht aus Namen, Typen und Struktur erkennbar ist.

### 4.1 Formatierung

- Verwende ein einheitliches, automatisiertes Format pro Sprache.
- Haskell: ein im Projekt festgeschriebener Formatter, z. B. Fourmolu oder Ormolu; nicht beide konkurrierend.
- TypeScript: Prettier beziehungsweise die bereits vereinbarte Projektformatierung, mit Semikolons und konsistenten Einrückungen gemäß Projektkonfiguration.
- SQL: konsistente Großschreibung von Schlüsselwörtern, sprechende Aliasnamen, strukturierte mehrzeilige Abfragen.
- Eine Zeile SOLL ungefähr 100 Zeichen nicht überschreiten. Lange Literale, URLs und generierte Dateien dürfen begründet abweichen.
- Keine komprimierten Handimplementierungen, aneinandergereihten Anweisungen oder schwer lesbaren Einzeiler.
- Ein Kontrollflussblock enthält eine klar erkennbare Aktion.
- Keine großflächigen Formatierungsänderungen zusammen mit fachlichen Änderungen. Mechanische Umformatierung als gesonderter Commit.

### 4.2 Namen

Namen MÜSSEN fachliche Bedeutung transportieren:

| Schwach | Bevorzugt |
| --- | --- |
| `r`, `ctx`, `n` in umfangreicher Geschäftslogik | `request`, `accountContext`, `currentSequence` |
| `doStuff`, `handleData` | `archiveOriginal`, `validateArchiveReceipt` |
| `valid`, `check` | `isValidCloudMapping`, `validateStoredOriginal` |
| `data` als interne Variable ohne Kontext | `storedSession`, `archiveReceipt` |

Kurze Namen sind in kleinen lokalen Ausdrücken und offensichtlichen mathematischen Operationen zulässig. Verwende ein konsistentes fachliches Vokabular. Gleichartige Begriffe dürfen nicht unbemerkt unterschiedliche Bedeutungen erhalten.

### 4.3 Funktionen und Bedingungen

Eine Funktion SOLL eine verständliche, zusammenhängende Verantwortung besitzen. Funktionslänge ist ein Warnsignal, kein Selbstzweck.

- Ab etwa 30–40 Zeilen fachlicher Logik: Verantwortlichkeiten überprüfen.
- Ab drei verschachtelten Kontrollflussebenen: Guard Clauses, Pattern Matching oder benannte Hilfsfunktionen erwägen.
- Mehrere unabhängige fachliche Prüfungen MÜSSEN benannt oder in klar getrennte Guard-Blöcke gegliedert werden.
- Keine langen booleschen Ausdrücke, die Identität, Datenformat, Zeitstempel und Integrität in einer einzigen Bedingung vermischen.
- Fehlerpfade sollen früh und eindeutig erkennbar sein.
- Keine Funktionszerlegung in bedeutungslose Einzeiler ausschließlich zur Erfüllung einer Längenvorgabe.

### 4.4 Konkretes Beispiel: Archiv-Adapter

Unerwünschtes Muster:

```typescript
if (!validMapping(mapping) || mapping.accountId !== accountId ||
    mapping.cloudId !== pending.sessionId ||
    !uuid.test(pending.operationId) ||
    !validOriginal(pending.text)) {
  throw Error("invalid_local_operation");
}
```

Die fachlichen Prüfungen sind zusammengefasst. Änderungen an einer Regel erschweren das Verständnis der übrigen Regeln.

Bevorzugte Struktur (illustrativer Ausschnitt, keine vollständige Implementierung):

```typescript
export async function adaptVerifiedArchive(
  accountId: string,
  mapping: CloudMapping,
  pending: ArchiveRequest,
  receipt: ArchiveReceipt,
  original: CloudSession,
): Promise<FrontendArchiveResult> {
  validateLocalOperation(accountId, mapping, pending);

  const expectedDigest = await hashOriginal(pending.text);

  validateArchiveReceipt(
    accountId,
    pending,
    receipt,
    expectedDigest,
  );

  validateStoredOriginal(
    accountId,
    pending,
    original,
    expectedDigest,
  );

  return createFrontendArchiveResult(mapping, pending, original);
}
```

Die aufgerufenen Funktionen MÜSSEN alle bisherigen fachlichen Prüfungen, Fehlersemantiken und Sicherheitsanforderungen bewahren. Diese Skizze ersetzt weder die bestehende Implementierung noch ihre Tests.

Der aufrufende Code soll sich wie ein Ablaufplan lesen. Die Unicode-Prüfung bleibt beispielsweise in einer klar benannten, gesondert testbaren Funktion.

### 4.5 Kommentare

Kommentare erklären **warum** eine Entscheidung existiert, welche Invariante geschützt wird und welche Voraussetzungen gelten.

Ein Kommentar wie "Nur Identity darf diesen Konstruktor verwenden" reicht nicht aus, wenn die Modulgrenze seine Nutzung weiterhin allgemein erlaubt. Wo möglich, MUSS der Code diese Einschränkung tatsächlich erzwingen.

Veraltete oder widersprüchliche Kommentare werden bei der Änderung korrigiert. Auskommentierter Altcode gehört in die Versionshistorie.

## 5. Architektur: Evolutionary Modular Monolith

Ein modularer Monolith ist die Ausgangsarchitektur. Fachmodule erhalten klar definierte Verantwortlichkeiten und öffentliche Schnittstellen.

Vorgesehene fachliche Grenzen, die bei Bedarf wachsen:

```text
src/
  Core/
  Modules/
    Identity/
    Entitlements/
    Writing/
    Memory/
    Sync/
    Search/
    Refine/
    Live/
    Billing/
    Export/
  Infrastructure/
    Database/
    HTTP/
    Security/
  Application.hs
```

Diese Struktur ist eine Orientierung, kein Auftrag, leere Module anzulegen.

### 5.1 Abhängigkeitsrichtung

- Fachlogik hängt nicht von HTTP-Frameworks, SQL-Treibern oder konkreten Hosting-Plattformen ab.
- HTTP-DTOs werden explizit in validierte Fachtypen übersetzt.
- Infrastruktur implementiert konkrete Persistenz-, Transport- und externe Integrationsaufgaben.
- Die Composition Root verbindet konkrete Implementierungen.
- Fachmodule greifen über kleine, dokumentierte Schnittstellen auf andere Fachmodule zu.
- Zirkuläre Modulabhängigkeiten sind unzulässig.
- Gemeinsame primitive Typen gehören nur dann in `Core`, wenn sie tatsächlich fachübergreifend stabil sind.
- Kein Sammelmodul für beliebige Hilfsfunktionen, DTOs und Geschäftsregeln.

### 5.2 Einfache Abstraktionen

Konkrete Datentypen und Funktionen sind der Standard. Typeclasses, abstrakte Repositories, Reader-Umgebungen und generische Frameworks brauchen einen konkreten Nutzen, etwa mehrere Implementierungen oder eine notwendige Testgrenze.

Es ist zulässig, eine kleine Fachdomäne in einer einzigen Datei zu beginnen. Eine Aufteilung erfolgt bei erkennbarer fachlicher Verantwortung oder tatsächlicher Komplexität.

Keine spekulativen Microservices, universellen Entity-Frameworks, generischen Event-Busse oder Plugin-Systeme ohne belegte Anforderung.

### 5.3 Transaktionsgrenzen

Modularisierung verändert nicht automatisch die Transaktionsgrenze. Original, erforderlicher Changefeed-Eintrag, Idempotenznachweis und Receipt müssen atomar gespeichert werden.

Die fachliche Archivierungsoperation koordiniert mehrere kleine Verantwortlichkeiten innerhalb einer gemeinsamen Transaktion.

Optionale Such-, Statistik- und Veröffentlichungsprojektionen dürfen die dauerhafte Speicherung des Originals nicht verhindern. Falls nachgelagerte Verarbeitung nötig ist, wird ein dauerhaft gespeicherter, idempotenter Job innerhalb der Primärtransaktion vorgemerkt und getrennt verarbeitet.

## 6. Haskell-Standard

### 6.1 Typen und Schnittstellen

- Exportierte Funktionen MÜSSEN explizite Typsignaturen besitzen.
- Verwende `newtype` für fachlich verschiedene Identitäten und Einheiten.
- Verwende algebraische Datentypen für Zustände und erwartete Fehler.
- Verberge Konstruktoren, wenn ihre direkte Benutzung Invarianten umgehen kann.
- Smart Constructors validieren externe Werte.
- Fachliche Zustandsübergänge sind möglichst reine, total definierte Funktionen.
- Keine implizite Umwandlung von Fehlern in Erfolg, leere Daten oder Standardkonten.

Beispiel:

```haskell
data ArchiveError
  = InvalidOriginal
  | AccountMismatch
  | OperationConflict
  | SessionUnavailable
  deriving (Eq, Show)

validateArchive
  :: ArchiveRequest
  -> Either ArchiveError ValidatedArchive
```

Illustrativ: konkrete Namen und Fehlerwerte müssen zum genehmigten Vertrag passen.

### 6.2 Effekte und Fehler

- Erwartbare fachliche Fehler werden als typisierte Ergebnisse modelliert.
- Datenbank- und Netzwerkfehler besitzen eine definierte Übersetzung an der passenden Systemgrenze.
- Keine unkontrollierten partiellen Funktionen wie `head`, `fromJust`, `read`, `undefined` oder `error` in produktiver Fachlogik.
- Ausnahmen dürfen nicht so breit abgefangen werden, dass asynchrone Cancellation oder Programmierfehler als regulärer Erfolg erscheinen.
- Ressourcen werden mit geeigneten Scoped-Resource-Mechanismen wie `bracket` freigegeben.
- Transaktionen müssen bei Fehlern zurückgerollt werden; ein Receipt darf erst nach erfolgreichem Commit ausgegeben werden.
- Keine unkontrollierten Hintergrundthreads oder unbegrenzten Warteschlangen.

### 6.3 Sprach- und Build-Regeln

- Erweiterungen nur bei konkretem Nutzen; lokal deklarieren, wenn sie nicht projektweit nötig sind.
- Explizite Modul-Exports, bevorzugt präzise Imports und qualifizierte Namen bei Konflikten.
- Keine ungenutzten Imports, toten Funktionen oder unvollständigen Pattern Matches.
- Mindestens die vereinbarten Compiler-Warnungen aktiv halten; neue Warnungen im geänderten Code beseitigen.
- Keine Warnungsunterdrückung ohne dokumentierten Grund.
- Formatter und gegebenenfalls HLint reproduzierbar in CI ausführen.
- Der freigegebene Ziel-Stack muss gebaut und getestet werden. Ein alternativer lokaler GHC-Build ist ergänzende Evidenz, kein Ersatz.

## 7. TypeScript-Standard und Cloud-Adapter

- `strict` TypeScript-Konfiguration für den Adapter.
- Keine Verwendung von `any`, unkontrollierten Type Assertions oder `@ts-ignore` in Sicherheits-, Persistenz- und Integritätslogik.
- Netzwerkantworten sind bis zur Laufzeitvalidierung untrusted data.
- Gemeinsame DTOs werden aus dem genehmigten Vertrag abgeleitet oder durch Contract Tests dagegen geprüft.
- Validierung, Mapping, Transport und IndexedDB-Persistenz getrennt behandeln.
- Reine Adapterfunktionen führen keine Netzwerkaufrufe und keine versteckten Schreiboperationen aus.
- Keine Cloud-Abhängigkeit in WRITE, keine automatischen Uploads unfertiger privater Texte.
- Kontowechsel, Logout und verspätete Responses müssen explizit behandelt werden.
- Lokale und globale ID-Zuordnung sowie Cursor werden dauerhaft und atomar gespeichert.
- Sequenzen außerhalb des JavaScript-Safe-Integer-Bereichs werden als geprüfte Dezimalstrings behandelt.
- Unicode-Surrogate, exakte Leerzeichen, CRLF und NUL entsprechend dem freigegebenen Vertrag testen.
- Ein Text-Hash bestätigt Datenübereinstimmung; er ersetzt keine Authentifizierung oder Autorisierung.

Die vorliegenden Dateien unter `contracts/adapter/` sind Integrationsproben. Sie dürfen erst nach Freigabe und tatsächlichen Ende-zu-Ende-Tests als produktive Adapter betrachtet werden.

## 8. PostgreSQL-Standard

### 8.1 Datenmodell

- Stabile Identitäten und Eigentümerschaft sind explizite relationale Eigenschaften.
- Unveränderliche Originale werden getrennt von veränderlicher Organisation, Metadaten und Suchprojektionen behandelt.
- Fremdschlüssel mit Eigentümerbezug schützen vor kontenübergreifenden Beziehungen.
- Datenbank-Constraints drücken tatsächlich geltende fachliche Invarianten aus.
- JSONB dient kontrollierten, versionierten Erweiterungen; Identität, Sicherheit und Kernbeziehungen bleiben explizit.
- Keine Normalisierung von Originaltexten; Suchaufbereitung arbeitet auf einer separaten Projektion.
- Abgeleitete Projektionen müssen aus Originaldaten reproduzierbar sein.
- Persistente Archivierungsreferenzen dürfen nicht versehentlich von temporär aufbewahrten Changefeed-Ereignissen abhängen.

### 8.2 SQL und Transaktionen

- Parameterisierte SQL-Abfragen sind Pflicht.
- Dynamische SQL-Identifikatoren benötigen eine feste Allowlist und korrekte Behandlung.
- Jede private Operation besitzt eine verifizierte Eigentümerzuordnung und geeignete RLS- und Rollenregeln.
- Transaktionslokaler Account-Kontext muss auf derselben Verbindung wie die fachliche Operation gesetzt werden.
- Ein frei setzbarer RLS-Kontext ersetzt keine Identitätsprüfung; RLS ist zusätzliche Absicherung.
- Runtime-Rollen besitzen minimale Berechtigungen, keine Superuser- oder BYPASSRLS-Rechte.
- Definiere die Sperrreihenfolge und Konsistenzsemantik pro Operation.
- Vermeide exklusive Schreibsperren bei reinen Leseoperationen, wenn die erforderliche Konsistenz anders garantiert werden kann.
- Ablaufzeiten müssen mit der tatsächlich vereinbarten Zeitsemantik geprüft werden; Transaktionsstart und reale Prüfzeit können auseinanderliegen.
- Verbindungsfehler, Lock-Timeouts, Deadlocks, Rollback und konkurrierende Operationen sind Testfälle.
- Keine unbegrenzten Abfragen oder ungebremsten Snapshot-Responses.

### 8.3 Such- und andere Projektionen

Ein valider, zulässiger Originaltext darf nicht aufgrund einer optionalen Suchindexierung verloren gehen. Teste auch große Texte mit vielen unterschiedlichen Wörtern und Datenbankgrenzen für Volltextvektoren.

Projektionen benötigen eine klar definierte Konsistenz, Fehlerbehandlung und Wiederaufbaustrategie. Fehlende oder verzögerte Suchergebnisse dürfen nicht als vollständige Suchabdeckung ausgegeben werden.

### 8.4 Migrationen

- Bereits angewandte Migrationen niemals rückwirkend still ändern.
- Jede neue Änderung erhält eine versionierte, nachvollziehbare Migration.
- Erweiterungen bevorzugt additiv einführen; bestehende Reader und Writer berücksichtigen.
- Bei inkompatiblen Änderungen eine Expand–Migrate–Contract-Strategie verwenden, sofern angemessen.
- Originale, Eigentümerzuordnungen und IDs müssen bei einer Migration erhalten bleiben.
- Datenmigrationen mit synthetischen Altbeständen und Grenzfällen testen.
- Destruktive Änderungen benötigen eine gesonderte Freigabe, geprüfte Wiederherstellung und einen konkreten Rollback-/Roll-forward-Plan.
- Keine parallelen DDL-Kopien ohne definierte kanonische Quelle. Review-Schema und ausgeführte Migrationen eindeutig unterscheiden.

## 9. Evolution der Session-Struktur

Das heutige Session-Modell ist eine Produktversion. Die fachliche Identität des Schreibakts, dessen unveränderte Originaldaten und die veränderliche Organisation sind getrennt zu behandeln.

Bei neuen Anforderungen MUSS geprüft werden:

| Änderung | Zu prüfende Grenze |
| --- | --- |
| Mehrere Fragmente pro Session | Writing, API-Version, Migration und Sync |
| Manuskript aus mehreren Sessions | Memory/Collections und Beziehungen |
| Neue Metadaten | Validierung, Schema-Version, Reader-Kompatibilität |
| Neuer REFINE-Workflow | Refine, Revisionen, Konfliktregeln |
| Weitere Veröffentlichungsarten | Publication/LIVE-Adapter |
| Neue Authentifizierung | Identity und Integrationsgrenzen |
| Neues Abonnementmodell | Entitlements, nicht Originalpersistenz |

Vermeide eine universelle Zukunftsdatenstruktur. Eine neue Architekturentscheidung benötigt einen konkreten Änderungstreiber und beschreibt, welche Module und Verträge betroffen sind.

## 10. API- und Contract-Qualität

- Die freigegebene OpenAPI-Spezifikation und versionierte Schemas sind verbindlich.
- Transportmodelle, Domänentypen und SQL-Zeilenmodelle sind unabhängig weiterentwickelbar.
- Keine direkte automatische Veröffentlichung von Datenbankzeilen als öffentliche API.
- Schreib-Requests werden nach ihrem Vertrag strikt validiert. Response-Reader müssen gemäß Kompatibilitätsregeln additive Änderungen vertragen.
- Statuscodes, Fehlerformate, Größenlimits, Pflichtfelder, Nullbarkeit und Versionsregeln sind explizit.
- Idempotenzschlüssel und Request-Fingerprints müssen nach einem festgelegten Verfahren erzeugt und geprüft werden.
- Keine unkontrollierten Breaking Changes. Vertragsänderungen benötigen gemeinsame Frontend-/Backend-Abstimmung, Fixtures und CHANGELOG.
- Teste alte Reader gegen neue kompatible Producer sowie Fehler- und Grenzfälle.
- Generierte Artefakte nicht manuell ändern; Generator und Ergebnisse müssen konsistent sein.

## 11. Authentifizierung, Autorisierung und Datenschutz

- Ein produktiver verifizierter Account-Kontext darf ausschließlich an einer kontrollierten Identity-Grenze entstehen.
- Tokenprüfung, Widerruf, Ablauf und Benutzerstatus werden serverseitig kontrolliert.
- Keine Administrator-Fallbacks, Entwicklungsidentitäten in gehosteten Builds oder impliziten Standardkonten.
- Identität, Eigentümerschaft und Entitlements getrennt modellieren.
- Lese-, Export-, Archivierungs-, Sync-, LIVE- und Löschberechtigungen separat definieren.
- Keine privaten Manuskripte, Suchanfragen, Roh-Payloads, Login-Links oder Zugangsdaten in Logs, Traces, Fehlerantworten oder Test-Fixtures.
- Secrets gehören weder in Git noch in öffentliche Dokumentation.
- Cookie-, CSRF-, CORS-, Proxy- und Native-Client-Regeln gemäß geprüftem Auth-Vertrag implementieren.
- Sicherheitsrelevante Zugriffe, Widerruf und konkurrierende Änderungen brauchen eigene Integrationstests.
- Keine Behauptung von Ende-zu-Ende-Verschlüsselung, solange sie nicht tatsächlich implementiert und nachgewiesen ist.

## 12. LIVE als unabhängige Domäne

LIVE MUSS getrennte Identitäten, Berechtigungen, Daten und Lebenszyklen besitzen. Private Writing-Sessions werden nicht direkt als öffentliche Datenquelle verwendet.

- Start, Pause, Resume, Stop und Sichtbarkeit sind explizite Zustandsübergänge.
- Nur freigegebene Inhalte werden an LIVE übermittelt; keine automatischen privaten Outbox-Replays.
- Persistente öffentliche Ereignisse sind pro Broadcast geordnet und idempotent.
- Flüchtige Draft-Updates haben eine gesonderte, begrenzte Lebensdauer.
- SSE-Reconnect und Replay prüfen Sichtbarkeit und Berechtigung erneut.
- PostgreSQL LISTEN/NOTIFY ist ein Wecksignal; persistente Ereignisse ermöglichen Recovery.
- Begrenzte Subscriber-Queues, Backpressure, Lease/Timeout und kontrollierter Shutdown.
- Keine dauerhafte Datenbankverbindung pro Zuschauer ohne konkreten und getesteten Grund.
- Autorenzugriffe, Zuschauerzugriffe und private Cloud-Persistenz bleiben isoliert.
- Reaktionen, Community und Terminplanung erst bei tatsächlicher Produktanforderung ergänzen.

## 13. Teststandard

Tests belegen fachliches Verhalten. Eine hohe Zahl bestandener Beispiele allein belegt keine ausreichende Abdeckung.

### 13.1 Mindestanforderungen je Änderung

| Änderung | Erforderliche Nachweise |
| --- | --- |
| Fachliche Regel | Positive, negative und Grenzwert-Unit-Tests |
| Reine Invariante | Property-based Tests, sofern sinnvoll |
| SQL oder Transaktion | Integrationstest mit echtem isoliertem PostgreSQL |
| API oder DTO | Contract Tests, HTTP-Fehlerfälle, Kompatibilitätsprüfung |
| Auth/Berechtigung | Zwei unabhängige Konten, fehlende/abgelaufene/widerrufene Identität, Race-Tests |
| Idempotenz | Gleicher Vorgang mehrfach, abweichender Payload, verlorene Response nach Commit |
| Migration | Altbestand, Upgrade, Integritätsvergleich und Wiederherstellung |
| Sync | Lücken, Duplikate, Pagination, Snapshot, Cursor-Verfall, parallele Änderungen |
| LIVE | Autorisierung, Isolation, Reconnect, Pause/Stop, langsame Leser |
| Refactoring | Bestehende Regressionstests und Nachweis gleicher Semantik |

### 13.2 Unabhängigkeit

- Tests verwenden isolierte, reproduzierbare Fixtures; keine ungenannte Abhängigkeit von der Reihenfolge anderer Tests.
- Tests müssen einzeln ausführbar sein.
- Keine produktiven Datenbanken oder privaten Manuskripte.
- Fehlerfälle dürfen nicht ausschließlich gemockt werden, wenn reale Datenbanksemantik entscheidend ist.
- Bei Concurrency-Tests tatsächliche parallele Verbindungen verwenden und überprüfbare Synchronisationspunkte setzen.
- Property-based Tests sollen relevante Unicode-, Identitäts-, Zustands- und Reihenfolgeinvarianten prüfen.
- Tests von Fehlerszenarien prüfen auch, welche Zustände unverändert bleiben.
- Eine nicht ausgeführte Prüfung wird als nicht ausgeführt dokumentiert.

### 13.3 Qualitätsgates

Vor Abnahme produktiver Änderungen müssen die für das Arbeitspaket relevanten Gates erfüllt sein:

1. Reproduzierbarer Build mit freigegebenem Ziel-Stack.
2. Formatierungsprüfung und Compiler-/TypeScript-Prüfung.
3. Unit- und Property-based Tests.
4. Relevante PostgreSQL-Integrationstests.
5. Contract- und Kompatibilitätstests.
6. Sicherheits- und Regressionstests.
7. Dokumentation der Migration und Auswirkungen.
8. Nachvollziehbarer Review des Diffs.

Fehlende CI-Infrastruktur ist als offene technische Aufgabe zu erfassen. Dieser Guide allein richtet keine CI ein.

## 14. Performance und Betriebsqualität

- Optimierung basiert auf Messungen und konkreten Lastprofilen.
- Schreiblatenz, Datenbanktransaktion, Sync und LIVE besitzen getrennte Lastmodelle.
- Keine unbegrenzten Request-Bodies, Queues, Connection-Pools, Event-Replays oder Antwortgrößen.
- Rate-Limits und Ressourcenlimits vor kostspieliger Verarbeitung durchsetzen.
- Streaming- und Hintergrundprozesse benötigen definierte Lifecycle- und Fehlerregeln.
- Health- und Readiness-Endpunkte unterscheiden tatsächliche Betriebsbereitschaft von bloßer Prozessverfügbarkeit.
- Logs und Metriken ermöglichen Fehleranalyse ohne private Nutzdaten.
- Backup und Restore praktisch prüfen. Ein existierendes Backup allein belegt keine Wiederherstellbarkeit.
- Keine Kapazitäts- oder Verfügbarkeitsbehauptung ohne gemessene Evidenz.

## 15. Abhängigkeiten, Build und Repository-Hygiene

- Festgeschriebene und reproduzierbare Toolchain verwenden.
- Neue Dependencies benötigen Zweck, Wartungsstatus, Lizenz- und Sicherheitsbetrachtung.
- Unnötige Dependencies und unbenutzte Experimente entfernen.
- Keine großen Formatierungs-, Dependency- und Architekturänderungen mit einer fachlichen Änderung vermischen.
- Kleine, fachlich zusammenhängende Commits.
- Keine generierten Build-Artefakte, Caches, Secrets oder personenbezogenen Testdaten committen.
- Branch-, Merge- und Deployment-Freigaben respektieren.
- Code-Reviews behandeln konkrete Diffs, keine pauschalen Qualitätsversprechen.

## 16. Dokumentation und Architekturentscheidungen

Für ein wachsendes Fachmodul dokumentieren:

- Verantwortung und explizite Nicht-Verantwortlichkeiten.
- Öffentliche Schnittstelle und Abhängigkeiten.
- Fachliche Invarianten.
- Transaktions- und Fehlersemantik.
- Datenmodell und relevante Migrationen.
- Teststrategie.
- Bekannte Grenzen und geplante Änderungen.

Wesentliche Entscheidungen werden als ADR dokumentiert, zum Beispiel bei Auth-Verfahren, Session-Struktur, Sync-Reihenfolge, Suchprojektionen oder LIVE-Transport.

Ein ADR enthält Kontext, konkrete Alternativen, Entscheidung, Konsequenzen, Risiken und Anlass für eine spätere Neubewertung.

Fachliche Referenzbibliothek des Projekts: *Haskell in Depth* (Vitaly Bragilevsky), *Just Use Postgres* (Denis Magda), *The Art of PostgreSQL* (Dimitri Fontaine) und *Designing Data-Intensive Applications* (Martin Kleppmann). Bei literaturgestützten Reviews konkrete Kapitel oder Stellen aus der tatsächlich verfügbaren Ausgabe prüfen und belegen. Keine erfundenen Quellenangaben. Diese Datei formuliert projektspezifische Regeln, keine wörtlichen Buchauszüge.

## 17. Spezifischer Qualitätsbacklog des frühen Genesis-Kerns

Bei Arbeit an diesen Bereichen MUSS der aktuelle Code zuerst geprüft werden. Historische Befunde sind keine Behauptung, dass der Fehler im neuesten Commit weiterhin vorhanden ist.

| Bereich | Prüfpunkte |
| --- | --- |
| `contracts/adapter/receipt.ts` | Lesbare Formatierung, getrennte benannte Validierungsschritte, unveränderte Prüflogik |
| `Infrastructure.DB.Archive` | Fachliche Verantwortlichkeiten, getrennte Berechtigungen, atomare Transaktionsgrenze |
| `Core.Types` / Identity | Konstruktionsgrenze verifizierter Account-Kontexte |
| `Writing.Domain` | Entkopplung von Domänentypen und versionierten HTTP-Codecs |
| Search | Große gültige Originale dürfen nicht wegen optionaler Indexierung scheitern |
| Sync | Archivierungsreferenz auch nach Changefeed-Retention verfügbar halten |
| Datenbankzugriffe | Lesesperren, Ablaufzeitsemantik und Lock-Reihenfolge prüfen |
| Tests | Unabhängige Fixtures, Property Tests, echter Ziel-Stack |
| Migrationen | Kanonische Quelle, versionierte Weiterentwicklung und Restore-Evidenz |

Risiken durch Originalverlust, unberechtigten Zugriff, unzulässige Veröffentlichung oder unkorrekte Bestätigungen haben Vorrang vor kosmetischem Refactoring.

## 18. Verbindliche Definition of Done

Dot und alle Entwickler müssen diese Prüfliste vor Abschluss eines Arbeitspakets ausfüllen.

- [ ] Ich habe den aktuellen Code und den betroffenen Vertrag geprüft.
- [ ] Die Änderung hat eine konkrete fachliche Begründung und begrenzten Umfang.
- [ ] Namen, Formatierung, Typen und Kontrollfluss sind unmittelbar verständlich.
- [ ] Neue Abstraktionen besitzen einen konkreten Nutzen.
- [ ] Modulgrenzen und Abhängigkeitsrichtung bleiben nachvollziehbar.
- [ ] Originalintegrität, Benutzerisolation und lokaler Schreibfluss sind geschützt.
- [ ] Erwartete Fehler und Seiteneffekte sind explizit.
- [ ] API-, Schema- und Migrationskompatibilität sind geklärt.
- [ ] Alle relevanten Prüfungen wurden tatsächlich ausgeführt und dokumentiert.
- [ ] Sicherheits-, Datenschutz- und Regressionstests sind berücksichtigt.
- [ ] Bekannte Einschränkungen, offene Gates und Ausnahmen sind transparent.
- [ ] Dokumentation und Vertragsänderungen sind aktualisiert.
- [ ] Der Diff enthält keine unbeabsichtigten Änderungen, privaten Daten oder Secrets.
- [ ] Es wurden keine unfreigegebenen Produktionsänderungen vorgenommen.

Nicht anwendbare Punkte werden kurz begründet. Ein fehlgeschlagenes oder nicht ausführbares Pflicht-Gate darf nicht als bestanden dargestellt werden. Der Entwicklungsstand bleibt entsprechend als experimentell, blockiert oder unvollständig gekennzeichnet.

### Abschlussbericht pro Arbeitspaket

```text
Aufgabe:
Ausgangscommit:
Geänderte Module/Dateien:
Fachliche Invarianten:
Architekturentscheidungen:
Build/Toolchain:
Ausgeführte Tests und konkrete Ergebnisse:
Nicht ausgeführte Prüfungen:
Offene Risiken / Ausnahmen:
Vertrags- und Migrationsauswirkungen:
Commit / PR:
Production:
```

## 19. Abschlussprinzip

Die Software muss über Jahre hinweg verständlich bleiben. Jede neue Funktion wird so implementiert, dass ihre fachliche Absicht, ihre Grenzen und ihre Auswirkungen auf bestehende Funktionen aus dem Code erkennbar sind.

**Verständlichkeit, Datenintegrität, Sicherheit und Veränderbarkeit sind Bestandteile der Implementierung.**

**minimalType — The Writer’s Terminal.**
