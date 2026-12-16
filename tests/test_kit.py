"""Führt die Skript-Schritte aus deploy.yml und tools/set-secrets.sh gegen Attrappen aus.

Nicht prüfbar ist hier, was nur auf GitHub bzw. beim Hoster gilt: Übergabe der Secrets an den Workflow,
echtes lftp, Apache-Regeln. Das zeigt erst ein Staging-Deployment.
"""
import http.server
import os
import pathlib
import pty
import select
import subprocess
import tempfile
import threading
import time

import yaml

ROOT = pathlib.Path(__file__).resolve().parent.parent
FLOW = yaml.safe_load((ROOT / ".github/workflows/deploy.yml").read_text())
STEPS = {s["name"].split(" (")[0]: s["run"] for s in FLOW["jobs"]["deploy"]["steps"] if "run" in s}
KEY = "abcdefghij0123456789"


def ok(name, cond, info=""):
    if not cond:
        raise SystemExit(f"✗ {name}\n{info}")
    print(f"✓ {name}")


def repo(tmp):
    (tmp / "public").mkdir()
    (tmp / "public/index.html").write_text("<h1>neu</h1>")
    (tmp / "public/.htaccess").write_text("# Projekt\n")
    (tmp / "public/a.map").write_text("")
    git = ["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
    subprocess.run(["git", "init", "-q"], cwd=tmp, check=True)
    subprocess.run([*git, "commit", "-q", "--allow-empty", "-m", "x"], cwd=tmp, check=True)


def step(name, tmp, **env):
    """Ein Schritt wie auf dem Runner: bash -e, nur die übergebenen Variablen."""
    script = STEPS[name].replace("--retry-delay 5", "--retry-delay 1")
    full = {"PATH": f"{tmp}/bin:{os.environ['PATH']}", "HOME": str(tmp), "RUNNER_TEMP": str(tmp), "LANG": "C.UTF-8",
            "GITHUB_OUTPUT": str(tmp / "output"), "TARGET": "staging", "PREFIX": "STAGING", **env}
    p = subprocess.run(["bash", "-e", "-c", script], cwd=tmp, env=full, text=True, capture_output=True, timeout=60)
    return p.returncode, p.stdout + p.stderr


def program(tmp, name, text):
    (tmp / "bin").mkdir(exist_ok=True)
    f = tmp / "bin" / name
    f.write_text("#!/usr/bin/env bash\n" + text)
    f.chmod(0o755)


class Host(http.server.BaseHTTPRequestHandler):
    """Stellt den geschützten Staging-Server nach; Verhalten über Klassenwerte."""
    drops, index, protected, deletes = 0, b"<h1>neu</h1>", True, True

    def do_GET(self):
        if Host.drops > 0:                # Verbindung ohne Antwort abbrechen (wie der TLS-Abbruch)
            Host.drops -= 1
            self.close_connection = True
            return
        cookie = self.headers.get("Cookie", "")
        if f"key={KEY}" in self.path:
            return self.answer(302, [("Location", "/"), ("Set-Cookie", f"staging_key={KEY}; path=/")])
        if Host.protected and cookie != f"staging_key={KEY}":
            old = [("Set-Cookie", "staging_key=alt; path=/; expires=Thu, 01-Jan-1970 00:00:00 GMT")]
            return self.answer(403, old if cookie and Host.deletes else [])
        self.answer(200, [], Host.index)

    def answer(self, code, headers, body=b""):
        self.send_response(code)
        for h in headers:
            self.send_header(*h)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def test_ready(tmp):
    rc, out = step("Umgebung eingerichtet?", tmp, APP_URL="")
    ok("ohne APP_URL: übersprungen, nicht rot", rc == 0 and "ok=false" in (tmp / "output").read_text(), out)
    rc, out = step("Umgebung eingerichtet?", tmp, APP_URL="https://x", TARGET="prod")
    ok("unbekannte Umgebung: Abbruch", rc != 0, out)


def test_htaccess(tmp):
    name = "Staging-.htaccess"
    rc, out = step(name, tmp, HTPASSWD="", ACCESS_KEY="zu-kurz", APP_URL="https://dev.example.org")
    text = (tmp / "public/.htaccess").read_text()
    ok("ungültiger Schlüssel: Abbruch, Datei unverändert", rc != 0 and text == "# Projekt\n", out)
    rc, out = step(name, tmp, HTPASSWD="", ACCESS_KEY=KEY, APP_URL="https://dev.example.org/")
    text = (tmp / "public/.htaccess").read_text()
    ok("Staging-.htaccess: noindex, Schlüssel, Cookie-Domain", rc == 0 and text.startswith("# Projekt\n")
       and "noindex" in text and f"CO=staging_key:{KEY}:dev.example.org:525600" in text, out + text)


def test_upload(tmp):
    program(tmp, "lftp", 'cat > "$HOME/lftp.txt"\n')
    env = dict(SFTP_HOST="h", SFTP_USER="u", LFTP_PASSWORD="geheim", SFTP_PATH="/p", SFTP_KNOWN_HOSTS="h ssh-ed25519 A")
    # Aus public/ heraus würde *.map ohne „set -f“ zu a.map; im Projektordner liegt deshalb auch eine.
    (tmp / "b.map").write_text("")
    rc, out = step("Hochladen", tmp, **env, PUBLIC_EXCLUDE="contact.php *.map")
    sent = (tmp / "lftp.txt").read_text()
    ok("Upload: spiegelt public/ ohne Ausnahmen", rc == 0 and
       "mirror --reverse --delete --parallel=4 --exclude-glob contact.php --exclude-glob *.map public public" in sent, out + sent)
    ok("Upload: Host-Schlüssel geprüft, Passwort nicht im Skript", "StrictHostKeyChecking=yes" in sent and "geheim" not in sent)
    rc, out = step("Hochladen", tmp, **{**env, "LFTP_PASSWORD": ""}, PUBLIC_EXCLUDE="")
    ok("fehlendes Secret: Abbruch mit Namen", rc != 0 and "STAGING_SFTP_PASSWORD fehlt" in out, out)


def test_health(tmp):
    srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Host)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    env = dict(APP_URL=f"http://127.0.0.1:{srv.server_port}", AUTH_USER="", AUTH_PASS="", ACCESS_KEY=KEY)
    run = lambda **kw: step("Gesundheitscheck", tmp, **{**env, **kw})
    rc, out = run()
    ok("Gesundheitscheck grün bei richtigem Stand", rc == 0, out)
    Host.drops = 2
    rc, out = run()
    ok("Verbindungsabbruch wird wiederholt", rc == 0 and Host.drops == 0, out)
    Host.index = b"<h1>alt</h1>"
    rc, out = run()
    ok("alte Startseite: rot", rc != 0 and "nicht die hochgeladene" in out, out)
    Host.index, Host.deletes = b"<h1>neu</h1>", False
    rc, out = run()
    ok("veraltetes Cookie bleibt: rot", rc != 0 and "nicht gelöscht" in out, out)
    Host.protected = False
    rc, out = run()
    ok("Schutz wirkt nicht: rot", rc != 0 and "statt 403" in out, out)
    rc, out = run(TARGET="production", PREFIX="PROD")
    ok("Produktion: ohne Schlüssel-Prüfung grün", rc == 0, out)
    srv.shutdown()


def dialog(cmd, env, answers):
    """Skript im Pseudo-Terminal bedienen: je Eintrag (Text abwarten, Antwort)."""
    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe(cmd[0], cmd, env)
    out, seen, answers, end = "", 0, list(answers), time.time() + 20
    while time.time() < end:
        if select.select([fd], [], [], 0.2)[0]:
            try:
                data = os.read(fd, 4096)
            except OSError:
                break
            if not data:
                break
            out += data.decode(errors="ignore")
        if answers and answers[0][0] in out[seen:]:
            seen = len(out)
            os.write(fd, (answers.pop(0)[1] + "\n").encode())
    else:
        os.kill(pid, 9)
    return os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]), out


def test_secrets(tmp):
    program(tmp, "gh", '''
case "$1 $2" in
  "secret list") echo STAGING_SFTP_USER ;;
  "variable list") ;;
  *) printf '%s|%s=%s\\n' "$*" "$GH_TOKEN" "$(cat)" >> "$HOME/gh.txt" ;;
esac
''')
    program(tmp, "ssh-keyscan", 'cat "$HOME/host.pub"\n')
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", tmp / "k"], check=True)
    (tmp / "host.pub").write_text("sftp.example.org " + " ".join((tmp / "k.pub").read_text().split()[:2]) + "\n")
    env = {"PATH": f"{tmp}/bin:{os.environ['PATH']}", "HOME": str(tmp), "LANG": "C.UTF-8", "TERM": "dumb"}
    rc, out = dialog([str(ROOT / "tools/set-secrets.sh"), "konto/projekt", "staging"], env, [
        ("GitHub-Token", "tok"), ("SFTP_HOST (", "sftp://falsch"), ("SFTP_HOST (", " sftp.example.org "),
        ("SFTP_USER existiert", ""), ("SFTP_PASSWORD (", "pass wort"), ("wiederholen", "pass wort"),
        ("SFTP_PATH (", "."), ("Übernehmen?", "j"), ("ACCESS_KEY (", ""), ("APP_URL (", "https://dev.example.org")])
    log = (tmp / "gh.txt").read_text() if (tmp / "gh.txt").exists() else ""
    ok("set-secrets: setzt die Werte im Zielprojekt", rc == 0 and
       "secret set STAGING_SFTP_HOST -R konto/projekt|tok=sftp.example.org\n" in log and
       "STAGING_SFTP_PASSWORD -R konto/projekt|tok=pass wort\n" in log and
       "STAGING_SFTP_PATH -R konto/projekt|tok=.\n" in log and "STAGING_SFTP_KNOWN_HOSTS" in log and
       "variable set STAGING_APP_URL -R konto/projekt|tok=https://dev.example.org" in log, out + log)
    ok("set-secrets: Übersprungenes bleibt, Verdecktes erscheint nicht",
       "SFTP_USER" not in log and "ACCESS_KEY" not in log and "pass wort" not in out and "tok\r" not in out, out)


def test_template():
    """Die Vorlage muss genau die Secrets und Eingaben übergeben, die der Workflow kennt."""
    call = FLOW[True]["workflow_call"]     # YAML 1.1 liest den Schlüssel „on“ als True
    job = yaml.safe_load((ROOT / "vorlage/deploy.yml").read_text())["jobs"]["deploy"]
    ok("Vorlage passt zum Workflow", set(job["secrets"]) == set(call["secrets"]) and set(job["with"]) == set(call["inputs"]))


test_template()
for test in (test_ready, test_htaccess, test_upload, test_health, test_secrets):
    with tempfile.TemporaryDirectory() as d:
        repo(pathlib.Path(d))
        test(pathlib.Path(d))
print("ALLES OK")
