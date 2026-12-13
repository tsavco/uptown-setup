#!/bin/bash
# UpTown – Ersteinrichtung des Servers (einmalig, als root).
# Enthält keine Firmendaten und keine Prompts.
set -euo pipefail
REPO="git@github.com:tsavco/uptown.git"
HOME_DIR="/opt/uptown"
KEY="$HOME_DIR/.ssh/deploy_key"
LOG="/var/log/uptown-setup.log"
exec > >(tee -a "$LOG") 2>&1

echo "== UpTown Einrichtung startet: $(date) =="

# 1. System aktualisieren, Grundpakete, automatische Sicherheitsupdates
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get -y upgrade
apt-get -y install git ufw caddy unattended-upgrades
dpkg-reconfigure -f noninteractive unattended-upgrades

# 2. Firewall: nur Web (80/443). Kein SSH – Zugriff nur über die Hetzner-Konsole.
ufw default deny incoming
ufw default allow outgoing
ufw allow 80/tcp
ufw allow 443/tcp
ufw --force enable

# 3. Eigener Benutzer für UpTown (ohne Login)
id uptown >/dev/null 2>&1 || useradd --system --home-dir "$HOME_DIR" --create-home --shell /usr/sbin/nologin uptown
install -d -m 700 -o root -g root "$HOME_DIR/.ssh"

# 4. Lese-Schlüssel für GitHub erzeugen (nur einmal)
if [ ! -f "$KEY" ]; then
  ssh-keygen -t ed25519 -N "" -C "uptown-1 deploy (nur lesen)" -f "$KEY"
fi
ssh-keyscan -t ed25519 github.com > "$HOME_DIR/.ssh/known_hosts" 2>/dev/null
export GIT_SSH_COMMAND="ssh -i $KEY -o UserKnownHostsFile=$HOME_DIR/.ssh/known_hosts -o IdentitiesOnly=yes"

# 5. Schlüssel vorübergehend als Webseite zeigen, damit er in GitHub eingetragen werden kann
mkdir -p /var/www/setup
PUB="$(cat "$KEY.pub")"
cat > /var/www/setup/index.html <<HTML
<!doctype html><meta charset="utf-8"><title>UpTown Einrichtung</title>
<body style="font-family:sans-serif;max-width:760px;margin:40px auto">
<h2>UpTown – Lese-Schlüssel für GitHub</h2>
<p>In GitHub: Repository <b>uptown</b> → Settings → Deploy keys → Add deploy key.<br>
Title: <b>uptown-1</b>. Den Haken „Allow write access“ <b>nicht</b> setzen.</p>
<textarea rows="4" style="width:100%" readonly onclick="this.select()">$PUB</textarea>
<p>Danach richtet sich der Server von selbst fertig ein. Diese Seite verschwindet dann.</p></body>
HTML
cat > /etc/caddy/Caddyfile <<CADDY
:80 {
  root * /var/www/setup
  file_server
}
CADDY
systemctl restart caddy
IP="$(hostname -I | awk '{print $1}')"
echo
echo "=============================================================="
echo " Jetzt im Browser öffnen:  http://$IP"
echo " Den Schlüssel dort in GitHub eintragen. Ich warte hier."
echo "=============================================================="

# 6. Warten, bis GitHub den Schlüssel kennt, dann holen
until git ls-remote "$REPO" >/dev/null 2>&1; do sleep 10; done
echo "Schlüssel akzeptiert. Hole UpTown ..."
[ -d "$HOME_DIR/app/.git" ] || git clone "$REPO" "$HOME_DIR/app"

# 7. Update-Programm und 5-Minuten-Abgleich einrichten
cat > /usr/local/bin/uptown-update <<'UPD'
#!/bin/bash
# Holt die neueste Version aus GitHub und spielt sie ein, wenn sich etwas geändert hat.
set -euo pipefail
cd /opt/uptown/app
export GIT_SSH_COMMAND="ssh -i /opt/uptown/.ssh/deploy_key -o UserKnownHostsFile=/opt/uptown/.ssh/known_hosts -o IdentitiesOnly=yes"
ALT="$(git rev-parse HEAD)"
git fetch --quiet origin main
git reset --quiet --hard origin/main
NEU="$(git rev-parse HEAD)"
if [ "$ALT" != "$NEU" ] || [ ! -f /opt/uptown/.eingespielt ] || [ "$(cat /opt/uptown/.eingespielt)" != "$NEU" ]; then
  echo "$(date '+%F %T') Einspielen $NEU"
  bash deploy/apply.sh
  echo "$NEU" > /opt/uptown/.eingespielt
fi
UPD
chmod 755 /usr/local/bin/uptown-update

cat > /etc/systemd/system/uptown-update.service <<'SVC'
[Unit]
Description=UpTown: neueste Version holen und einspielen
After=network-online.target
[Service]
Type=oneshot
ExecStart=/usr/local/bin/uptown-update
SVC
cat > /etc/systemd/system/uptown-update.timer <<'TMR'
[Unit]
Description=UpTown: alle 5 Minuten nach Updates schauen
[Timer]
OnBootSec=1min
OnUnitActiveSec=5min
Persistent=true
[Install]
WantedBy=timers.target
TMR
systemctl daemon-reload
systemctl enable --now uptown-update.timer
/usr/local/bin/uptown-update

rm -rf /var/www/setup
echo "== UpTown ist eingerichtet: $(date) =="
