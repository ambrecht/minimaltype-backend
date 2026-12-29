# ALPHA-01 — Installationskandidat (Linux amd64)

**Keine Ausführungsfreigabe.** Die folgenden Befehle sind ein Ablaufplan für
Konstantin nach unabhängiger Prüfung und ausdrücklicher Freigabe. Nicht auf
Verdacht auf dem bestehenden Server ausführen. Echte Manuskripte bleiben bis
zur persönlichen Abnahme ausgeschlossen. Keine Änderungen an der bisherigen
Node.js-API, PostgreSQL 16, Vercel-Produktion oder anderen Nginx-Sites.

## Ausgangslage und Vertrauensgrenzen

Vercel betreibt das Frontend und den Hosted-BFF. Der separate Haskell-Runtime
`minimaltype-alpha` nimmt ausschließlich authentifizierte Service-Anfragen an.
Vercel authentifiziert sich über TLS mit geprüfter Zertifikatskette und den
serverseitigen `X-MinimalType-Alpha-Key`; die Benutzeridentität besitzt eine
separate, widerrufbare Authentifizierung. Der BFF verwaltet die Passkey-Prüfung
und darf nur für das fest eingerichtete Besitzerkonto handeln. Die Service-
Credential ist selbst privilegiert; eine Kompromittierung erfordert Sperrung
und Rotation, nicht bloß ein neues Browser-Cookie.

Auf Hetzner bleiben nur zwei neue isolierte Dienste: Haskell (maximal 512 MiB,
0,5 CPU, GHC-Heap 256 MiB) und PostgreSQL 17.12 (maximal 384 MiB, 0,5 CPU).
Beide Werte sind zunächst Grenzen für den Ein-Personen-Test, keine gemessene
Kapazitätszusage. PostgreSQL hat keinen Host-Port, sein Netzwerk ist intern.
Haskell ist nur über den Host-Loopback `127.0.0.1:8789` erreichbar. Der
vorbereitete Nginx-Gateway `api-alpha.ambrecht.de` bleibt zunächst auf 503.
Das alte Labor (`minimaltype-mvp01`, eigener Netzwerk-/Volume-Name) wird nicht
umgewandelt; dessen synthetische Daten werden nicht importiert.

Der Quellstand und die SHA-256-Dateien im GitHub-Actions-Artefakt
`minimaltype-alpha-linux-amd64-<exact commit>` sind bindend. Docker-Build und
GHC-Stack laufen nur in CI, nicht auf Hetzner und nicht unter Windows. Der
Runtime-Layer enthält nur den gehosteten ausführbaren Prozess, nicht den MVP,
GHC, Node.js, Test-Fixtures oder Secrets. PostgreSQL-Image ist auf den exakten
linux/amd64-Digest festgelegt. Debian-Basisimage und Stack-Snapshot sind
gepinnt; Debian-Paketupdates sind Build-Eingaben, sodass zukünftige Builds
nicht notwendigerweise bitidentisch sind. Die ausgelieferte Image-ID und
Artefaktprüfsummen sichern den tatsächlich geprüften Build.

## Schritt 0 — nur lesen (zuerst Betreiberbestätigung)

Prüfe auf dem Hetzner-Host, ohne Konfigurationsdateien oder Credentials
anzuzeigen:

```sh
uname -m
free -m
df -h /opt
sudo ss -ltn | grep -E ':(8789|5432|443)\b' || true
sudo docker ps --format '{{.Names}} {{.Status}} {{.Ports}}'
sudo systemctl is-active nginx postgresql@16-main pm2-typewriter-user
sudo nginx -t
```

Port 8789 muss frei sein. Die vorhandenen Dienste müssen aktiv sein. Die
bereits eingerichtete TLS-Site muss weiterhin auf den vorgesehenen 503-Gate
zeigen; keine anderen Domains berühren. Zusätzliche 896 MiB neben bestehendem
MVP könnten den Server überlasten. Die bisherige synthetische Sicherung liegt
laut Übergabe unter `/opt/minimaltype-alpha-backups`; vor dem Stoppen des Labs
separat validieren. Erst nach Freigabe und geprüftem Backup bei Bedarf **nur**
`docker stop minimaltype-mvp01` ausführen. Das Volume und Container bleiben
unverändert erhalten. Keinesfalls Speicherlimits des Altservers blind erhöhen.

## Schritt 1 — geprüften Build übertragen (nach Freigabe)

Aus dem erfolgreichen CI-Lauf des exakt freigegebenen Commits beide Dateien
`release.tar.gz` und `release.tar.gz.sha256` laden. Die SHA-256-Prüfsumme im
Download vor dem Upload verifizieren (`Get-FileHash` unter PowerShell, lokal
keine Kompilierung). Upload per SCP in **neues** Staging-Verzeichnis. Auf dem
Host im Staging-Verzeichnis:

```sh
sha256sum --strict -c release.tar.gz.sha256
# COMMIT ist exakt aus dem geprüften GitHub-Lauf zu übernehmen.
COMMIT='<40-stelliger freigegebener Backend-Commit>'
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]]
install -d -m 700 /opt/minimaltype-alpha01/releases
mkdir -m 700 "/opt/minimaltype-alpha01/releases/$COMMIT"
tar -xzf release.tar.gz -C "/opt/minimaltype-alpha01/releases/$COMMIT"
cd "/opt/minimaltype-alpha01/releases/$COMMIT"
sha256sum -c SHA256SUMS
python3 -c 'import json,sys; assert json.load(open("ALPHA01_RELEASE_MANIFEST.json"))["backendCommit"] == sys.argv[1]' "$COMMIT"
gzip -dc runtime-image.tar.gz | docker load
# Vergleiche die folgende Image-ID exakt mit runtimeImageId im Manifest.
docker image inspect --format '{{.Id}}' "minimaltype-alpha:$COMMIT"
```

Bei Unstimmigkeiten abbrechen, nicht Prüfsummen ersetzen. Kein
`docker system prune`, `docker volume prune` oder `docker compose down -v`.
Das DB-Image wird per Digest von der öffentlichen Registry gezogen, ohne
Entwicklungspakete/Binary-Build auf dem Host.

## Schritt 2 — frische Alpha-Zugangsdaten und Datenbank

Nur einmalig mit noch nicht vorhandenem Alpha-Secret-Verzeichnis, Root-Shell
und überprüftem Commit im freigegebenen Release-Verzeichnis:

```sh
./bin/create-secrets.sh /opt/minimaltype-alpha01/secrets
install -d -m 700 /opt/minimaltype-alpha01/backups
umask 077
printf 'ALPHA_IMAGE=minimaltype-alpha:%s\nALPHA_SECRETS_DIR=/opt/minimaltype-alpha01/secrets\nALPHA_BACKUP_DIR=/opt/minimaltype-alpha01/backups\n' "$COMMIT" > /opt/minimaltype-alpha01/release.env
ln -s "/opt/minimaltype-alpha01/releases/$COMMIT" /opt/minimaltype-alpha01/current
cd /opt/minimaltype-alpha01/current
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 config --quiet
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 up -d --wait --wait-timeout 60 db
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 run --rm --no-deps migrate
```

`-p mt-alpha01` ist immer explizit. Neue Volume-ID `mt-alpha01_pgdata`,
getrennt vom MVP-Volume. Die DB-Guard prüft Host, Port, Datenbankname,
PostgreSQL-Version (17.12), Ledger und dedizierten Marker; niemals einen
fremden Datenbankbestand übernehmen. Migrationen werden aus ihrem geprüften
Manifest in einem DB-Session-Lock ausgeführt. Eine unvollständige Migration
wird nicht automatisch wiederholt. Alt-Migrationen unverändert lassen.

Dateien im Secret-Verzeichnis enthalten unabhängig erzeugte 256-Bit-Werte.
Der Runtime sieht **nicht** das Admin-Passwort. `alpha_app` ist lediglich
Mitglied von `genesis_app`, `alpha_auth` lediglich der neuen engen
`genesis_alpha_auth`-Gruppe (keine alte Magic-Link-Autorität). Die Owner-
Initialisierung ist bewusst separat und keine öffentliche Registrierungs-API.

## Schritt 3 — explizite einmalige Eigentümerregistrierung vorbereiten

Erzeuge im privaten Passwortmanager oder einer ausschließlich eigenen,
vertraulichen Konsole einen zufälligen 64-stelligen Hex-Wert; weder in den
Chat noch in PowerShell-Transkripte, SSH-Ausgabekopien oder GitHub einfügen.
Starte den interaktiven Owner-Step aus dem freigegebenen Release-Verzeichnis.
Gib den Wert am nicht-echoenden Prompt ein; das Skript speichert nur den Hash.

```sh
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 run --rm --no-deps owner
# UUID (keine Zugangsdaten) für MT_ALPHA_OWNER_ID im Hosted-BFF:
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 run --rm --no-deps owner id
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 up -d --wait --wait-timeout 90 backend
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 exec -T backend /usr/local/bin/alpha-healthcheck
```

Die Eigentümerzuordnung ist einmalig; ein zweiter Versuch wird abgelehnt.
Keine Admin-Fallback-Identität. Cloud-Berechtigung wird getrennt und explizit
für 90 Tage eingerichtet. Das Enrollment-Fenster beträgt 30 Minuten; plane
Vercel-Konfiguration und freigegebenen Ingress vorher. Bei abgelaufenem ersten Enrollment oder Verlust des Passkeys muss der
Eigentümer den separaten Offline-Recovery-Vorgang ausdrücklich bestätigen
(siehe ALPHA01_OPERATIONS.md); keine manuelle Rollen- oder Token-Umgehung. Das genaue Frontend-Origin/RP-ID-Verfahren wird
im passenden Frontend-Branch festgelegt. Passkeys an eine stabile exakte
HTTPS-Origin binden, nicht an wechselnde Vercel-Deployment-Adressen. Die aktuelle Datenbank unterstützt nur einen Passkey-Datensatz. Ein
zweiter unabhängiger Passkey ist noch ein separates Abnahmegate vor Nutzung
echter Manuskripte; Offline-Recovery bleibt hierfür kein Ersatz.

Den Service-Key ausschließlich über die persönliche sichere Vercel-
Secret-Verwaltung im **separaten Alpha-Projekt/Preview** eintragen; keine
NEXT_PUBLIC-Konfiguration, keine URL, kein Chat, kein `cat` im protokollierten
SSH-Ablauf. Die Secret-Namen und die bestätigte Origin sind dem Frontend-
Release zu entnehmen. Vercel-Authentication bleibt aktiv und ist kein Ersatz
für den eigentlichen Owner-Passkey.

## Schritt 4 — explizites Freigabegate für Nginx

Erst wenn Runtime-CI, sichere Passkey-Implementierung, Frontend-Vertrag,
separat bereitgestellte Preview, Header-Prüfung und DB-Ready bestätigt sind,
darf der vorbereitete Nginx-Gateway geändert werden. Vor Änderung sichern:

- ausschließlich `/etc/nginx/sites-available/minimaltype-alpha` in neue
  bestätigte Sicherungsdatei mit Modus 600 kopieren;
- `nginx/alpha-http-context.conf` als eigenen Include im vorhandenen `http{}`,
  z. B. `/etc/nginx/conf.d/minimaltype-alpha-limits.conf`, installieren;
- `nginx/alpha-proxy.conf` nach
  `/etc/nginx/snippets/minimaltype-alpha-proxy.conf` installieren;
- `nginx/alpha-ingress.location.conf` als eigenen Snippet ablegen und **nur**
  in den vorbereiteten HTTPS-`server{}` von `api-alpha.ambrecht.de` inkludieren.
  Bestehendes `location / { return 503; }` und TLS/ACME unverändert erhalten.
  Kein Whole-Server-Template überschreibt bestehende Zertifikatspfade.

Vor Reload `nginx -t`, danach ausschließlich bei Erfolg `systemctl reload nginx`.
Der Ingress erlaubt nur die implementierten GET-/POST-Pfade, begrenzt Body
auf 3.800.000 Bytes und Requests/Verbindungen vor dem Upstream. Keine
Cookie-, Origin-, Forwarded- oder beliebigen Client-Header werden geleakt.
Die Service-Key-Prüfung erfolgt zwingend im Haskell-Runtime vor dessen
Body-Verarbeitung. Nginx streamt begrenzte Requests an den Backend-Prozess,
damit anonyme Uploads nicht zunächst vollständig auf Host-Disk gepuffert
werden. Direkter Browserzugriff erhält keine CORS-Freigabe. Private
Request-Pfade, Bodies und Header werden nicht in Nginx-Access-Logs erfasst.

Nach Reload echtes öffentliches HTTPS mit Zertifikatsprüfung testen, nicht
`curl -k`. Anonymer Zugriff auf `/api/ready` und private Endpunkte muss
abgewiesen sein; synthetische Login-Pfade dürfen nicht geroutet werden. Nur
vom autorisierten BFF dürfen die privaten Endpunkte erfolgreich sein. Ein
Healthcheck allein gilt nicht als Auth-Abnahme. Bestehende Dienste und alte
Domain weiterhin unverändert prüfen. Kein Test mit echten Manuskripten.

## Rollback

Bei Fehlfunktion zuerst den Nginx-503-Gate wiederherstellen (nur gesicherte
Alpha-Datei; `nginx -t`, Reload). Stoppe ausschließlich `mt-alpha01 backend`
und bei Bedarf `db`; niemals Volumes entfernen. Die alte API/Produktion
läuft unabhängig weiter. Das alte synthetische MVP darf bei Bedarf privat
neu gestartet werden, aber niemals als öffentliches Upstream-Ziel.

Ein Image-Rollback ist nur mit nachweislich kompatibler DB-Migration erlaubt.
Bis zur Prüfung des Migration-Ledgers und Wiederherstellung aus dem Backup
bleibt das Gateway geschlossen. `current`/`release.env` nur auf exakt
geprüfte zusammengehörige Commits umstellen. Kein automatischer Downgrade,
keine Migration löschen, keine Neuinitialisierung realer Daten. Restore
zunächst in frische isolierte Umgebung, siehe ALPHA01_BACKUP_RESTORE.md.
