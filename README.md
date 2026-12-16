# deploy-kit

Gemeinsames Deployment für PHP- und statische Projekte auf IONOS: GitHub Actions, Upload per SFTP.
Projekte binden den Workflow per Verweis ein und behalten nur ihre eigene CI und ihre Zugangsdaten.

| Auslöser im Projekt | Ziel |
|---|---|
| Push auf `develop` | Staging (`noindex`, optional Schlüssel-Link oder Passwort) |
| Push auf `main` | Produktion (nur Stände aus `main`) |
| Run workflow | Umgebung und Stand wählen, zugleich der Rollback |

Ablauf: CI des Projekts → Upload von `public/` (gespiegelt: auf dem Host Überzähliges wird gelöscht) →
Gesundheitscheck (die Domain muss genau die hochgeladene `index.html` liefern).

## Projekt anbinden

Voraussetzungen im Projekt: ein Ordner `public/` mit `index.html` und ein `.github/workflows/ci.yml`, das
`workflow_call` mit der Eingabe `ref` anbietet.

1. **Host:** Ordner und SFTP-Benutzer je Umgebung anlegen. Die (Sub-)Domain zeigt auf `<Ordner>/public`,
   nicht auf den Ordner selbst (sonst 403). Alles neben `public/`, z. B. `config/`, bleibt unberührt.
2. **Workflow:** `vorlage/deploy.yml` nach `.github/workflows/deploy.yml` kopieren, `KONTO` und `COMMIT`
   ersetzen (voller Commit-Hash des Kits), bei Bedarf `public_exclude` setzen.
3. **Zugangsdaten:** im Terminal, hier im Kit:
   ```sh
   make secrets REPO=<konto>/<projekt> ENV=staging    # bzw. ENV=prod
   ```
   Gebraucht wird ein fine-grained Token nur für dieses Projekt mit „Secrets“ und „Variables“ auf
   „Read and write“. Er wird verdeckt abgefragt und nicht gespeichert.
4. Auf `develop` pushen.

**Grün heißt nicht immer hochgeladen:** Fehlt `*_APP_URL`, wird das Deployment mit Hinweis übersprungen.
`PROD_APP_URL` erst setzen, wenn die Domain auf den Produktionsordner zeigt.

## Secrets und Variablen

Im Projekt unter Settings → Secrets and variables → Actions, mit Präfix `STAGING_` bzw. `PROD_`.

| Secret | Inhalt |
|---|---|
| `*_SFTP_HOST`, `*_SFTP_USER`, `*_SFTP_PASSWORD` | Zugang der Umgebung |
| `*_SFTP_PATH` | Projektordner aus Sicht des SFTP-Benutzers; `.`, wenn er schon darin landet |
| `*_SFTP_KNOWN_HOSTS` | Ausgabe von `ssh-keyscan -p 22 <host>` |
| `STAGING_ACCESS_KEY` | optional: Schlüssel-Link, mindestens 16 Buchstaben und Ziffern |
| `STAGING_AUTH_USER`, `STAGING_AUTH_PASSWORD` | nur mit `STAGING_HTPASSWD` |

| Variable | Inhalt |
|---|---|
| `*_APP_URL` | z. B. `https://dev.example.org`; schaltet die Umgebung frei |
| `STAGING_HTPASSWD` | optional: Pfad der `.htpasswd` auf dem Host (Basic Auth) |

**Schlüssel-Link:** `<APP_URL>/?key=<Schlüssel>` einmal je Gerät öffnen, das setzt ein Cookie für ein Jahr.
Ohne Cookie antwortet der Server überall mit 403. Zum Sperren das Secret ändern und neu deployen.

## Kit ändern

`make test` prüft Workflows und Skripte (actionlint, shellcheck, nachgestellte Server). SFTP, Apache-Regeln
und die Übergabe der Secrets zeigt erst ein echtes Staging-Deployment.

Projekte hängen an einem festen Commit. Eine Änderung wirkt erst, wenn im Projekt der Verweis angehoben
wird: erst in einem Projekt auf Staging prüfen, dann in den übrigen.

Dieses Repo ist öffentlich: keine Zugangsdaten, Hostnamen oder Schlüssel eintragen.
