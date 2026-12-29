# ALPHA-01 — Backup, Integrität und Wiederherstellung

Erste Zielwerte: RPO höchstens 24 Stunden, RTO höchstens zwei Stunden für
kleine private Alpha-Archive. **Hypothese bis zur tatsächlichen Messung**.
Kein Versprechen der Rettung bei Hostverlust ohne separat verwahrte Kopie.

Die Backup-Operation verwendet nur `mt_genesis_alpha` auf der dedizierten
PG17.12-Instanz; Ziel/Marker werden vor Beginn geprüft. `pg_dump` und eine
unabhängige SHA-256-Manifest-Abfrage lesen denselben exportierten Snapshot.
Concurrent Schreibvorgänge können weiterlaufen. Die Originaldaten, IDs,
Längen und SHA-256 werden durch einen Restore in einer frischen DB geprüft.
Die globalen Rollen werden mit `--no-role-passwords` gesichert; getrennte
Runtime-Secrets werden nicht in Backups geschrieben und müssen für echte
Wiederherstellung aus separater geschützter Konfiguration neu gesetzt werden.

Die Backup-Verzeichnisse (0700) enthalten vertrauliche Daten (auch bei
`originals.csv` die privaten Identifikatoren). Dateien bleiben 0600. Vor
Veröffentlichung eines neuen Backup-Verzeichnisses auf demselben lokalen
Dateisystem wird der Dump-Katalog und die SHA-256-Dateiliste geprüft.

## Tägliche Sicherung (nur nach Freigabe)

Im Alpha-Release-Verzeichnis einmalig einen Backup-Test durchführen:

```sh
cd /opt/minimaltype-alpha01/current
docker compose --env-file /opt/minimaltype-alpha01/release.env -p mt-alpha01 run --rm --no-deps backup
./bin/backup-status.sh /opt/minimaltype-alpha01/backups
```

Nach positivem Restore-Test und Eigentümerfreigabe die zwei Alpha-Systemd-
Unit-Dateien aus `systemd/` nach `/etc/systemd/system/` installieren, dann:

```sh
systemctl daemon-reload
systemctl enable --now minimaltype-alpha-backup.timer
systemctl list-timers minimaltype-alpha-backup.timer
```

Der Timer läuft täglich 03:15 UTC (bis 10 Minuten Jitter) und holt verpasste
Läufe nach. Er betrifft ausschließlich den Alpha-Backup-Job. Systemd-Status
und `backup-status.sh` regelmäßig lesen. Kein automatisches Löschen:
Zielaufbewahrung lokal 7 tägliche Sicherungen, extern verschlüsselt 4
wöchentliche und die 7 jüngsten täglichen. Solange die externe Aufbewahrung
nicht freigegeben und verifiziert ist, ältere Kopien nicht blind löschen;
Speicherstand prüfen und eine bewusste Aufbewahrungsentscheidung treffen.

## Unabhängiger Restore-Check

Auf ausreichend großem **isoliertem** Linux-amd64-Testhost ausführen (CI
führt ihn mit einem synthetischen Testtext aus). Nicht auf dem ausgelasteten
2-GB-Altserver parallel zu dessen Produktion. Ein geprüftes Backup-
Verzeichnis ausdrücklich wählen, keinen Browser oder öffentliche Datei:

```sh
BACKUP='<absolutes geprüftes Backup-Verzeichnis>'
BIN='<absolutes bin-Verzeichnis des geprüften Release>'
docker run --rm --network none --memory 384m --pids-limit 64 \
  --mount "type=bind,source=$BACKUP,target=/backup,readonly" \
  --mount "type=bind,source=$BIN,target=/release/bin,readonly" \
  --entrypoint /bin/bash \
  postgres:17.12-trixie@sha256:6114b760ee2297b648beb51c25a7beb32c5096e4a7c20d9f74191a58f6206934 \
  /release/bin/restore-check.sh
```

Keine existente Datenbank wird angesprochen. Ein neuer PostgreSQL-Cluster
wird im temporären Dateisystem des abgeschotteten Containers erzeugt,
Rollen und Dump werden mit Fehlerabbruch wiederhergestellt, und jede
Original-Byte-Prüfsumme wird gegen das snapshot-konsistente Manifest
verglichen. Der Test prüft ebenfalls die getrennten Runtime-Rollen. Das ist
mehr als `pg_restore -l`, aber noch kein vollständiges Disaster-Recovery
auf dem tatsächlichen Server. Ein echter Recovery-Run verlangt einen neuen
isolierten Deployment-Stand mit frischer Zugangsdatenvergabe, nachgewiesener
Passkey-/Session-Strategie, erneutem Frontend-End-to-End-Test und expliziter
Umschaltfreigabe. Keine Restore-Befehle gegen Live-Datenbanken.

## Verschlüsselte externe Kopie

Mit separat verifiziertem vollständigem GPG-Fingerprint des Eigentümers
kann eine Datei lokal verschlüsselt werden:

```sh
./bin/export-encrypted-backup.sh "$BACKUP" '<vollständiger verifizierter Fingerprint>' '<neue Datei>.tar.gpg'
```

Nur der explizit bestätigte Empfänger-Public-Key wird genutzt. Den privaten
Recovery-Schlüssel niemals auf dem Hetzner-Host speichern. Externe Ablage und
regelmäßiger Decryption-/Restore-Test müssen mit unabhängig kontrolliertem
Speicher eingerichtet werden; keine neuen Speicherkosten oder Uploads sind
hiermit genehmigt. Die verschlüsselte Datei enthält Daten, Rollen (ohne
Passwörter), Originalmanifest und SHA-256-Summen. Keine Behauptung von E2EE.
