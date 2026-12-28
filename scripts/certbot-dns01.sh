#!/bin/sh
# Emite e renova certificado wildcard (ex.: *.exemplo.com) no servidor Docker
# usando DNS-01 da Cloudflare via container oficial certbot/dns-cloudflare.
#
# IMPORTANTE: emita SEMPRE o wildcard (*.exemplo.com), nunca o nome literal do
# subdomínio aleatório de ingestão — assim o subdomínio não aparece em logs
# públicos de Certificate Transparency (crt.sh).
#
# Pré-requisito: crie ./certs/cloudflare.ini (permissão 600) com um API Token
# restrito apenas a Zone:DNS:Edit da zona:
#   dns_cloudflare_api_token = SEU_TOKEN_AQUI
#
# Uso:
#   CERT_DOMAIN="*.exemplo.com" CERT_EMAIL="voce@exemplo.com" ./scripts/certbot-dns01.sh issue
#   ./scripts/certbot-dns01.sh renew
set -eu

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_DIR"

CERT_NAME="${CERT_NAME:-rtmps-wildcard}"
CERT_DOMAIN="${CERT_DOMAIN:-}"
CERT_EMAIL="${CERT_EMAIL:-}"
CERTS_ROOT="${CERTS_DIR:-$PROJECT_DIR/certs/letsencrypt}"
CF_INI="$PROJECT_DIR/certs/cloudflare.ini"
MOTOR_CONTAINER="${MOTOR_CONTAINER:-spartan-live-motor}"

if [ ! -f "$CF_INI" ]; then
  echo "Falta o arquivo $CF_INI."
  echo "Crie com um API Token da Cloudflare (permissão apenas Zone:DNS:Edit):"
  echo "  mkdir -p certs && chmod 700 certs"
  echo "  printf 'dns_cloudflare_api_token = SEU_TOKEN\n' > certs/cloudflare.ini"
  echo "  chmod 600 certs/cloudflare.ini"
  exit 1
fi

chmod 600 "$CF_INI" 2>/dev/null || true
mkdir -p "$CERTS_ROOT"

compose_certbot() {
  docker compose -f docker-compose.yml -f docker-compose.rtmps.yml run --rm certbot "$@"
}

cert_hash() {
  fullchain="$CERTS_ROOT/live/$CERT_NAME/fullchain.pem"
  privkey="$CERTS_ROOT/live/$CERT_NAME/privkey.pem"
  if [ -f "$fullchain" ] && [ -f "$privkey" ]; then
    sha256sum "$fullchain" "$privkey" | sha256sum | awk '{print $1}'
  else
    echo "none"
  fi
}

cmd="${1:-}"
case "$cmd" in
  issue)
    if [ -z "$CERT_DOMAIN" ]; then
      echo "Defina CERT_DOMAIN (ex.: CERT_DOMAIN='*.exemplo.com' $0 issue)."
      exit 1
    fi
    if [ -n "$CERT_EMAIL" ]; then
      email_args="--email $CERT_EMAIL"
    else
      email_args="--register-unsafely-without-email"
    fi
    # shellcheck disable=SC2086
    compose_certbot certonly \
      --dns-cloudflare \
      --dns-cloudflare-credentials /cloudflare.ini \
      --dns-cloudflare-propagation-seconds 30 \
      --cert-name "$CERT_NAME" \
      --agree-tos \
      --non-interactive \
      $email_args \
      -d "$CERT_DOMAIN"
    echo "Certificado emitido em $CERTS_ROOT/live/$CERT_NAME/"
    ;;
  renew)
    BEFORE="$(cert_hash)"
    compose_certbot renew --quiet
    AFTER="$(cert_hash)"
    if [ "$BEFORE" != "$AFTER" ]; then
      echo "Certificado renovado; reiniciando $MOTOR_CONTAINER..."
      docker restart "$MOTOR_CONTAINER" >/dev/null
      echo "OK: $MOTOR_CONTAINER reiniciado."
    else
      echo "Certificado ainda válido; nada a reiniciar."
    fi
    ;;
  *)
    echo "Uso: $0 {issue|renew}"
    exit 1
    ;;
esac
