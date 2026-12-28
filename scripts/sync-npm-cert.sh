#!/bin/sh
# Sincroniza o certificado do NPM (192.168.1.6) para ./certs/ no servidor Docker (192.168.1.7)
# e reinicia o container spartan-live-motor SOMENTE se o certificado tiver mudado.
#
# Exemplo de uso manual ou no cron do 192.168.1.7 (1x por dia):
#   NPM_SSH="usuario@192.168.1.6" \
#   NPM_CERT_DIR="/mnt/pool/apps/npm/letsencrypt/live/npm-X" \
#   ./scripts/sync-npm-cert.sh
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

NPM_SSH="${NPM_SSH:?defina NPM_SSH (ex.: usuario@192.168.1.6)}"
NPM_CERT_DIR="${NPM_CERT_DIR:?defina NPM_CERT_DIR (caminho live/npm-X no 192.168.1.6)}"
LOCAL_DIR="${LOCAL_DIR:-$PROJECT_DIR/certs/live/rtmps}"
MOTOR_CONTAINER="${MOTOR_CONTAINER:-spartan-live-motor}"

mkdir -p "$LOCAL_DIR"
chmod 700 "$PROJECT_DIR/certs" "$LOCAL_DIR" 2>/dev/null || true

hash_certs() {
  if [ -f "$LOCAL_DIR/fullchain.pem" ] && [ -f "$LOCAL_DIR/privkey.pem" ]; then
    sha256sum "$LOCAL_DIR/fullchain.pem" "$LOCAL_DIR/privkey.pem" | sha256sum | awk '{print $1}'
  else
    echo "none"
  fi
}

BEFORE="$(hash_certs)"

# -L segue os symlinks do Let's Encrypt (live -> archive) para copiar os .pem reais.
rsync -azL --chmod=F600 \
  "${NPM_SSH}:${NPM_CERT_DIR%/}/fullchain.pem" \
  "${NPM_SSH}:${NPM_CERT_DIR%/}/privkey.pem" \
  "$LOCAL_DIR/"

AFTER="$(hash_certs)"

if [ "$BEFORE" != "$AFTER" ]; then
  echo "Certificado atualizado em $LOCAL_DIR; reiniciando $MOTOR_CONTAINER..."
  docker restart "$MOTOR_CONTAINER" >/dev/null
  echo "OK: $MOTOR_CONTAINER reiniciado."
else
  echo "Certificado inalterado; nada a reiniciar."
fi
