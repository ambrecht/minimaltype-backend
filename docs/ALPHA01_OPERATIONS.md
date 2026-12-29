# ALPHA-01 — Betrieb und Grenzen

Die Installation ist vor Eigentümerfreigabe ausschließlich ein CI-Kandidat.
Keine Servermaßnahmen wurden durch diese Änderung ausgeführt.

- Compose-Projekt `mt-alpha01`, ausschließlich neues PostgreSQL-Volume.
- `restart: unless-stopped`, `init: true`, explizite Stop-Fristen 30/60s.
- Prozess-Liveness `/api/health`, voneinander getrennte Readiness `/api/ready`.
  Readiness prüft den realen DB-Verbindungszustand und Eigentümerkontext.
  Docker-Healthcheck liest den Key in curl-Konfiguration auf stdin, nicht argv.
  Backend-Restart nach Prozessausfall erfolgt durch Docker. Ein `unhealthy`
  Status allein löst **keinen** Docker-Restart aus; erst den Fehler prüfen.
- Keine Verbindung zum alten PostgreSQL 16, keine Next-Builds auf Hetzner.
- Compose DB-Admin-Zugang ausschließlich in Migrate-/Owner-/Backup-Jobs und
  PostgreSQL selbst, nie im dauerhaften Haskell-Prozess. Runtime-Logins sind
  separat, nicht superuser oder BYPASSRLS. DB-Netzwerk ist intern.
- Begrenzte Logs (5 MB, 2 Dateien je Dienst). Keine Manuskripte, Credentials,
  ausführlichen SQL-/Request-Payloads oder privaten Pfade protokollieren.
- Keine automatische Produktionsfreigabe bei CI; kein externes Deployment.

## Lesende Prüfungen (nach Installation)

```sh
cd /opt/minimaltype-alpha01/current
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 ps
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 exec -T backend /usr/local/bin/alpha-healthcheck
free -m
df -h /opt
docker stats --no-stream
systemctl is-active nginx postgresql@16-main pm2-typewriter-user
./bin/backup-status.sh /opt/minimaltype-alpha01/backups
```

`backup-status.sh` schlägt ab 26 Stunden ohne validiertes Backup oder
weniger als 1 GiB freiem Speicher fehl. Status regelmäßig kontrollieren;
keine automatisierte externe Benachrichtigung ohne eingerichteten Kanal.
Auf Docker-OOM, Speicher- und SQL-Timeouts achten; alte API darf nicht
beeinträchtigt werden. Keine ungeprüfte Erhöhung der Limits. CI-Restore und
synthetische Ein-Personen-Tests sind keine belastbaren Lasttests auf Hetzner.

## Update und Recovery

Vor jedem Update: Backend-Gate 503 schließen, Backup vollständig prüfen,
Migrationsänderungen separat reviewen, Image-ID und exakte Commits verifizieren.
Kein Update führt automatisch Schemaänderungen aus. Der dedizierte Migrate-Job
verifiziert die Hashkette und serialisiert concurrent Migrations per Advisory
Lock; `pending` nach Abbruch verlangt Review, nicht automatisches Replay.

Wenn der Service-Key kompromittiert ist: Gateway schließen, alle
Owner-Sessions kontrolliert widerrufen, neue unabhängige Service-Credential
in Runtime und Vercel sicher einrichten und echte Negativtests durchführen.
Cursor-Secret nicht zusammen mit dem Service-Key blind rotieren: alte
Sync-Cursor werden dadurch ungültig. DB-Login-Passwörter bewusst per
geprüftem Rotationsablauf in DB und Secret-Dateien gemeinsam ändern. Keine
Passkey-Wiederherstellung durch schwachen Fallback. Bei abgelaufenem ersten
Enrollment oder verlorenem Passkey ist ein separat freigegebener Offline-
Recovery-Vorgang möglich: 503-Gate schließen, Backend stoppen, Backup und
Wiederherstellbarkeit prüfen. Der Eigentümer erzeugt einen neuen 64-hex-Wert
privat und führt interaktiv `docker compose --env-file /opt/minimaltype-alpha01/release.env -p
mt-alpha01 run --rm --no-deps owner recover` aus. Der Prompt erwartet den
neuen geheimen Wert ohne Echo und die exakte vorhandene Owner-UUID als
Bestätigung. Der Transaktionsablauf sperrt Owner/Account, widerruft alle
alten Cloud-Sessions und ersetzt die alte Passkey-Registrierung mit einer
30-minütigen einmaligen Enrollment-Challenge. Konto, Archiv und Entitlement
bleiben unverändert. Kein ungeprüfter Reset, kein automatisches Wiederöffnen
des Gates. Browser-Negativtest für alte Passkey/Credentials, erneuter
korrekter Owner-Login und Originalintegrität sind Abnahmebedingungen.
Nicht im protokollierten SSH-Zwischenablageablauf eingeben. Sichere
Entitlement-Verlängerung ist vor Ablauf des privaten 90-Tage-Fensters eine
separate, explizite Eigentümerentscheidung.
