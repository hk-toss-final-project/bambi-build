#!/usr/bin/env sh
set -eu

DOMAIN="hktoss.elixirevo.com"
SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
PROJECT_DIR=$(dirname -- "$SCRIPT_DIR")
CERTIFICATE="$PROJECT_DIR/certbot/conf/live/$DOMAIN/fullchain.pem"
PRIVATE_KEY="$PROJECT_DIR/certbot/conf/live/$DOMAIN/privkey.pem"
GCP_METADATA_URL="http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip"
CHALLENGE_FILE=""

usage() {
  cat <<EOF
사용법:
  CERTBOT_EMAIL=ops@example.com ./scripts/issue-certificate.sh
  ./scripts/issue-certificate.sh ops@example.com

사전 조건:
  1. Cloudflare A 레코드 hktoss.elixirevo.com -> GCP VM 고정 외부 IP
  2. 최초 발급 중 Proxy status는 DNS only(회색 구름)
  3. GCP VPC/VM 방화벽에서 TCP 80, 443 허용
  4. bootstrap 설정이 포함된 bambi-build 배포 완료
EOF
}

fail() {
  echo "오류: $*" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null 2>&1 || fail "필수 명령을 찾을 수 없습니다: $1"
}

upsert_env() {
  env_name=$1
  env_value=$2
  if grep -q "^${env_name}=" .env; then
    sed -i "s|^${env_name}=.*|${env_name}=${env_value}|" .env
  else
    printf '%s=%s\n' "$env_name" "$env_value" >> .env
  fi
}

cleanup() {
  if [ -n "$CHALLENGE_FILE" ]; then
    rm -f "$CHALLENGE_FILE"
  fi
}

case "${1:-}" in
  -h|--help)
    usage
    exit 0
    ;;
esac

CERTBOT_EMAIL=${CERTBOT_EMAIL:-${1:-}}
case "$CERTBOT_EMAIL" in
  *@*.*) ;;
  *)
    usage >&2
    fail "Let's Encrypt 만료 알림을 받을 이메일을 인자 또는 CERTBOT_EMAIL로 지정하세요."
    ;;
esac

require_command curl
require_command docker
require_command getent
docker compose version >/dev/null 2>&1 || fail "Docker Compose plugin을 사용할 수 없습니다."

cd "$PROJECT_DIR"
[ -f docker-compose.yml ] || fail "docker-compose.yml을 찾을 수 없습니다: $PROJECT_DIR"
[ -f .env ] || fail ".env가 없습니다. 배포 워크플로를 먼저 실행하거나 운영 .env를 준비하세요."
[ -f nginx/nginx.bootstrap.conf ] || fail "nginx/nginx.bootstrap.conf가 없습니다. 최신 bambi-build를 배포하세요."
[ -f nginx/nginx.conf ] || fail "nginx/nginx.conf가 없습니다. 최신 bambi-build를 배포하세요."

mkdir -p certbot/www/.well-known/acme-challenge certbot/conf

if [ -s "$CERTIFICATE" ] && [ -s "$PRIVATE_KEY" ]; then
  echo "인증서가 이미 존재합니다: $CERTIFICATE"
  upsert_env NGINX_CONFIG_FILE nginx.conf
  docker compose up -d --force-recreate nginx
  docker compose exec -T nginx nginx -t
  docker compose --profile ops run --rm certbot certificates
  echo "재발급하지 않고 기존 인증서를 사용해 HTTPS 설정을 확인했습니다."
  exit 0
fi

echo "[1/6] Cloudflare DNS가 GCP VM을 직접 가리키는지 확인"
VM_PUBLIC_IP=$(curl -fsS --connect-timeout 2 -H 'Metadata-Flavor: Google' "$GCP_METADATA_URL" 2>/dev/null || true)
DNS_IPS=$(getent ahostsv4 "$DOMAIN" 2>/dev/null | awk '{print $1}' | sort -u || true)
[ -n "$DNS_IPS" ] || fail "$DOMAIN A 레코드를 확인할 수 없습니다. Cloudflare DNS 전파 후 다시 실행하세요."

echo "  DNS A: $(printf '%s' "$DNS_IPS" | tr '\n' ' ')"
if [ -n "$VM_PUBLIC_IP" ]; then
  echo "  VM IP: $VM_PUBLIC_IP"
  if ! printf '%s\n' "$DNS_IPS" | grep -Fxq "$VM_PUBLIC_IP"; then
    fail "DNS가 이 VM을 직접 가리키지 않습니다. Cloudflare Proxy status를 DNS only로 바꾸고 A 레코드를 $VM_PUBLIC_IP로 설정하세요."
  fi
else
  echo "  경고: GCP metadata에서 외부 IP를 읽지 못해 DNS/IP 일치 검사를 생략합니다." >&2
fi

echo "[2/6] Nginx를 HTTP/ACME bootstrap 설정으로 기동"
upsert_env NGINX_CONFIG_FILE nginx.bootstrap.conf
docker compose up -d --force-recreate nginx

echo "[3/6] 로컬·공개 HTTP-01 challenge 경로 사전 점검"
CHALLENGE_TOKEN="bambi-acme-preflight-$$"
CHALLENGE_FILE="$PROJECT_DIR/certbot/www/.well-known/acme-challenge/$CHALLENGE_TOKEN"
printf '%s\n' "$CHALLENGE_TOKEN" > "$CHALLENGE_FILE"
trap cleanup EXIT
trap 'cleanup; exit 1' HUP INT TERM

attempt=1
local_response=""
while [ "$attempt" -le 30 ]; do
  local_response=$(curl -fsS --connect-timeout 2 -H "Host: $DOMAIN" "http://127.0.0.1/.well-known/acme-challenge/$CHALLENGE_TOKEN" 2>/dev/null || true)
  [ "$local_response" = "$CHALLENGE_TOKEN" ] && break
  sleep 2
  attempt=$((attempt + 1))
done
[ "$local_response" = "$CHALLENGE_TOKEN" ] || fail "로컬 Nginx가 ACME challenge 파일을 제공하지 못합니다. docker compose logs nginx를 확인하세요."

public_response=$(curl -fsS --connect-timeout 5 --max-time 15 "http://$DOMAIN/.well-known/acme-challenge/$CHALLENGE_TOKEN" 2>/dev/null || true)
[ "$public_response" = "$CHALLENGE_TOKEN" ] || fail "외부에서 HTTP-01 경로에 접근할 수 없습니다. Cloudflare DNS only 설정과 TCP 80 방화벽을 확인하세요."

cleanup
CHALLENGE_FILE=""

echo "[4/6] Let's Encrypt 인증서 발급"
docker compose --profile ops pull certbot
docker compose --profile ops run --rm certbot certonly \
  --webroot \
  --webroot-path /var/www/certbot \
  --cert-name "$DOMAIN" \
  --domain "$DOMAIN" \
  --email "$CERTBOT_EMAIL" \
  --agree-tos \
  --no-eff-email \
  --non-interactive

[ -s "$CERTIFICATE" ] || fail "Certbot은 종료됐지만 인증서 파일이 없습니다: $CERTIFICATE"
[ -s "$PRIVATE_KEY" ] || fail "Certbot은 종료됐지만 개인키 파일이 없습니다: $PRIVATE_KEY"

echo "[5/6] HTTPS Nginx 설정으로 전환"
upsert_env NGINX_CONFIG_FILE nginx.conf
docker compose up -d --force-recreate nginx
docker compose exec -T nginx nginx -t

echo "[6/6] HTTP redirect와 공개 HTTPS 검증"
redirect_code=$(curl -sS -H "Host: $DOMAIN" -o /dev/null -w '%{http_code}' http://127.0.0.1/ || true)
[ "$redirect_code" = "308" ] || fail "HTTP redirect 응답이 308이 아닙니다: $redirect_code"
curl -fsS --resolve "$DOMAIN:443:127.0.0.1" "https://$DOMAIN/api/health" >/dev/null
curl -fsS "https://$DOMAIN/api/health" >/dev/null

echo
echo "HTTPS 적용 완료: https://$DOMAIN"
echo "Cloudflare 프록시를 사용할 경우 이제 Proxied(주황 구름)로 바꾸고 SSL/TLS 모드는 Full (strict)로 설정하세요."
echo "bambi-service-web GitHub Actions 변수도 확인하세요:"
echo "  NEXT_PUBLIC_MCP_SERVER_URL=https://$DOMAIN/mcp"
