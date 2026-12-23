#!/bin/zsh
# Starts or stops the local servers Mountwell's integration tests and acceptance journeys run against.
#
#   script/test-servers.sh start   # S3 (port 19400), WebDAV (19401), SFTP (19402) on 127.0.0.1 only
#   script/test-servers.sh stop
#   script/test-servers.sh status
#
# Nothing here needs administrator rights or changes system settings:
# - S3: script/test-servers/s3server.py (Python standard library, independent SigV4 check).
# - WebDAV: the Mac's own Apache (/usr/sbin/httpd) with mod_dav, run as you with a private config.
# - SFTP: the Mac's own OpenSSH (/usr/sbin/sshd) run as you on a private port, key sign-in only, with a
#   throwaway host key and client key. It doesn't touch Remote Login or ~/.ssh.
# Server data lives in $MOUNTWELL_TEST_SERVERS (default: ~/Library/Caches/mountwell-test-servers), never in the repo.
set -euo pipefail

HERE="${0:A:h}"
BASE="${MOUNTWELL_TEST_SERVERS:-$HOME/Library/Caches/mountwell-test-servers}"
S3_PORT="${MOUNTWELL_S3_PORT:-19400}"
DAV_PORT="${MOUNTWELL_DAV_PORT:-19401}"
SFTP_PORT="${MOUNTWELL_SFTP_PORT:-19402}"
S3_ACCESS="mountwell-test-access"
S3_SECRET="mountwell-test-secret-key-0123456789"
S3_BUCKET="mountwell-test"
DAV_USER="mountwell"
DAV_PASS="mountwell-dav-password"
ME="$(id -un)"

start() {
  mkdir -p "$BASE"/{s3,dav,sftp-root,sftp}
  stop >/dev/null 2>&1 || true

  # S3
  nohup /usr/bin/env python3 -I "$HERE/test-servers/s3server.py" "$BASE/s3" "$S3_PORT" "$S3_ACCESS" "$S3_SECRET" "$S3_BUCKET" \
    >"$BASE/s3.log" 2>&1 &
  echo $! >"$BASE/s3.pid"

  # WebDAV (Apache mod_dav, Basic auth over loopback)
  /usr/sbin/htpasswd -bc "$BASE/htpasswd" "$DAV_USER" "$DAV_PASS" >/dev/null 2>&1
  cat >"$BASE/httpd.conf" <<EOF
ServerRoot "/usr"
ServerName 127.0.0.1
Listen 127.0.0.1:$DAV_PORT
LoadModule mpm_prefork_module libexec/apache2/mod_mpm_prefork.so
LoadModule unixd_module libexec/apache2/mod_unixd.so
LoadModule authn_core_module libexec/apache2/mod_authn_core.so
LoadModule authn_file_module libexec/apache2/mod_authn_file.so
LoadModule authz_core_module libexec/apache2/mod_authz_core.so
LoadModule authz_user_module libexec/apache2/mod_authz_user.so
LoadModule auth_basic_module libexec/apache2/mod_auth_basic.so
LoadModule dav_module libexec/apache2/mod_dav.so
LoadModule dav_fs_module libexec/apache2/mod_dav_fs.so
LoadModule mime_module libexec/apache2/mod_mime.so
LoadModule log_config_module libexec/apache2/mod_log_config.so
PidFile "$BASE/httpd.pid"
ErrorLog "$BASE/httpd-error.log"
LogLevel warn
StartServers 2
MaxRequestWorkers 16
TypesConfig /private/etc/apache2/mime.types
DavLockDB "$BASE/DavLock"
LimitRequestBody 0
DocumentRoot "$BASE/dav"
<Directory "$BASE/dav">
  Dav On
  AuthType Basic
  AuthName "Mountwell test"
  AuthUserFile "$BASE/htpasswd"
  Require valid-user
</Directory>
EOF
  /usr/sbin/httpd -f "$BASE/httpd.conf" -k start

  # SFTP (private sshd, key sign-in only)
  [[ -f "$BASE/sftp/host_ed25519" ]] || ssh-keygen -q -t ed25519 -N "" -C "mountwell-test-host" -f "$BASE/sftp/host_ed25519"
  [[ -f "$BASE/sftp/client_ed25519" ]] || ssh-keygen -q -t ed25519 -N "" -C "mountwell-test-client" -f "$BASE/sftp/client_ed25519"
  cp "$BASE/sftp/client_ed25519.pub" "$BASE/sftp/authorized_keys"
  cat >"$BASE/sftp/sshd_config" <<EOF
Port $SFTP_PORT
ListenAddress 127.0.0.1
HostKey $BASE/sftp/host_ed25519
PidFile $BASE/sftp/sshd.pid
AuthorizedKeysFile $BASE/sftp/authorized_keys
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
AllowUsers $ME
Subsystem sftp /usr/libexec/sftp-server
EOF
  /usr/sbin/sshd -f "$BASE/sftp/sshd_config" -E "$BASE/sftp/sshd.log"

  # What the tests read.
  cat >"$BASE/env.json" <<EOF
{
  "s3": {"endpoint": "http://127.0.0.1:$S3_PORT", "access": "$S3_ACCESS", "secret": "$S3_SECRET", "bucket": "$S3_BUCKET",
         "control": "http://127.0.0.1:$S3_PORT/__control"},
  "webdav": {"url": "http://127.0.0.1:$DAV_PORT/", "user": "$DAV_USER", "password": "$DAV_PASS", "root": "$BASE/dav"},
  "sftp": {"host": "127.0.0.1", "port": $SFTP_PORT, "user": "$ME", "keyFile": "$BASE/sftp/client_ed25519",
           "hostKeyFile": "$BASE/sftp/host_ed25519.pub", "root": "$BASE/sftp-root"}
}
EOF
  sleep 1
  status
  echo "env: $BASE/env.json"
}

stop() {
  [[ -f "$BASE/s3.pid" ]] && kill "$(cat "$BASE/s3.pid")" 2>/dev/null || true
  rm -f "$BASE/s3.pid"
  [[ -f "$BASE/httpd.conf" ]] && /usr/sbin/httpd -f "$BASE/httpd.conf" -k stop 2>/dev/null || true
  [[ -f "$BASE/sftp/sshd.pid" ]] && kill "$(cat "$BASE/sftp/sshd.pid")" 2>/dev/null || true
  echo "stopped"
}

status() {
  for p in "$S3_PORT:S3" "$DAV_PORT:WebDAV" "$SFTP_PORT:SFTP"; do
    if nc -z -G 1 127.0.0.1 "${p%%:*}" 2>/dev/null; then echo "${p##*:} up on ${p%%:*}"; else echo "${p##*:} DOWN on ${p%%:*}"; fi
  done
}

case "${1:-status}" in
  start) start ;;
  stop) stop ;;
  status) status ;;
  path) echo "$BASE" ;;
  *) echo "usage: $0 start|stop|status|path" >&2; exit 2 ;;
esac
