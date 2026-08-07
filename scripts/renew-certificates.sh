#!/usr/bin/env sh
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
PROJECT_DIR=$(dirname -- "$SCRIPT_DIR")
CERTIFICATE="$PROJECT_DIR/certbot/conf/live/hktoss.elixirevo.com/fullchain.pem"

cd "$PROJECT_DIR"

if [ ! -s "$CERTIFICATE" ]; then
  echo "hktoss.elixirevo.com 인증서가 없습니다. README의 최초 발급 절차를 먼저 실행하세요." >&2
  exit 1
fi

docker compose --profile ops run --rm certbot renew \
  --webroot \
  --webroot-path /var/www/certbot \
  --quiet

# 갱신 대상이 없더라도 reload는 무중단이며, 갱신 직후 새 인증서를 확실히 읽게 한다.
docker compose exec -T nginx nginx -t
docker compose exec -T nginx nginx -s reload
