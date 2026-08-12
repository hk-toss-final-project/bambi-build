# Bambi Build

Bambi Build 관련 저장소입니다.

## Agent DB 배포 초기화

배포 워크플로는 최신 이미지를 받은 뒤 `agent-db`를 먼저 기동하고
`agent-db-init` one-shot 서비스를 실행합니다. 이 작업은 Agent API 이미지에 포함된
Migration과 개발 Seed를 적용하며, Migration 버전과 DB에 기록한 Seed Checksum이
이미 최신이면 해당 SQL을 건너뜁니다. 초기화가 실패해도 스택을 다시 기동해 서비스
장애를 막은 뒤 배포는 실패 처리합니다.

VM에서 같은 초기화 경로를 수동으로 실행하려면 다음 명령을 사용합니다.

```bash
docker compose up -d agent-db
docker compose run --rm agent-db-init
```

## 아침 브리핑 운영

Compose 기본 운영 흐름은 03:00 KST 준비 Job 접수, 05:00 사전 생성, 07:00 공개입니다.
`agent-worker-briefing` 3개 프로세스가 준비 Job을 상주 처리하며, 이 Worker가 없으면
접수된 Job은 Queue에 남아 생성 시각에 준비 Snapshot을 사용할 수 없습니다. 정기 생성
결과의 카드·본문·알림만 07시까지 숨기고, 사용자가 요청한 즉시 생성 결과는 바로 공개합니다.

```bash
docker compose ps agent-worker-briefing
docker compose logs agent-worker-briefing
```

## 외부 MCP Gateway

`mcp-server`는 Agent API 이미지에서 `python -m mcp_server.main`만 실행하는 전용
프로세스입니다. Nginx는 정확히 `/mcp`만 `mcp-server:8100`으로 전달하며 IP별 요청
제한을 적용합니다. 테스트 서버의 `agent-api`는 Swagger와 내부 API를 직접 확인할 수
있도록 호스트의 `${AGENT_API_HOST_PORT:-8000}` 포트에도 임시 공개됩니다. Cloudflare
프록시를 거치지 않는 `http://<GCP 외부 IP>:8000/docs`로 접속하며, 실제 내부 API
호출에는 `AGENT_INTERNAL_TOKEN`이 필요합니다. 운영 전에는 이 포트 매핑과 GCP 방화벽
규칙을 함께 제거해야 합니다.

공개 origin은 `https://hktoss.elixirevo.com` 하나로 통일합니다.

| 공개 경로 | 대상 서비스 |
| --- | --- |
| `/`, service-web 페이지 | `service-web:3000` |
| `/admin` | `admin-web:3000` |
| `/api`, OAuth authorization metadata | `backend:8080` |
| `/mcp`, protected-resource metadata | `mcp-server:8100` |

배포 워크플로는 VM의 `.env`를 아래 값으로 맞추고, service-api와 MCP 프로세스에
동일한 공개 origin을 주입합니다.

```dotenv
MCP_SERVER_URL=https://hktoss.elixirevo.com/mcp
OAUTH_ISSUER_URL=https://hktoss.elixirevo.com
OAUTH_AUTHORIZATION_PAGE_URL=https://hktoss.elixirevo.com/oauth/authorize
```

`bambi-service-web` 저장소의 GitHub Actions 변수도 설정한 뒤 이미지를 다시
빌드해야 합니다. `NEXT_PUBLIC_*` 값은 프론트 이미지 빌드 시 번들에 들어갑니다.

```text
NEXT_PUBLIC_MCP_SERVER_URL=https://hktoss.elixirevo.com/mcp
```

`NEXT_PUBLIC_API_URL`은 비워 두어 same-origin `/api`를 사용합니다.

Claude·ChatGPT UI는 `/.well-known/oauth-protected-resource`에서 OAuth issuer를 찾고,
`/.well-known/oauth-authorization-server`의 PKCE authorization/token/registration
endpoint를 사용합니다. 사용자는 서비스 웹에서 기존 계정으로 로그인해 `wiki:read`
권한을 승인합니다. 개발자·CLI용 기존 MCP API Key도 계속 사용할 수 있습니다.

### 배포 검증과 장애 진단

배포 워크플로는 공개 health만 확인하지 않고 아래 경계를 순서대로 검증합니다.

- service-api `/api/health`와 service-web·admin-web 공개 경로
- agent-api 컨테이너의 `/system/ready` (`200`이면 DB pool 준비 완료)
- 설정된 `AGENT_INTERNAL_TOKEN`으로 읽기 전용 MCP Key 목록 조회
- MCP 무인증 요청의 `401`과 OAuth authorization/protected-resource metadata

MCP Key 목록 검증은 `deploy-smoke` namespace를 조회만 하므로 Key나 사용자 데이터를
생성하지 않습니다. 어느 단계에서든 실패하면 `docker compose ps -a`와 backend,
agent-api, mcp-server, PostgreSQL의 최근 10분 로그를 Actions에 남긴 뒤 배포를
실패 처리합니다.

## 도메인과 TLS 최초 적용

1. GCP VPC 방화벽과 VM 방화벽에서 TCP 80/443을 엽니다.
2. 배포 워크플로를 한 번 실행합니다. 인증서가 없으면 자동으로
   `nginx.bootstrap.conf`를 선택해 HTTP와 ACME HTTP-01 경로를 엽니다.
3. Cloudflare DNS에 아래 A 레코드를 등록합니다. 최초 인증서 발급이 끝날 때까지
   Proxy status는 **DNS only(회색 구름)** 로 둡니다.

| Type | Name | IPv4 address | Proxy status | TTL |
| --- | --- | --- | --- | --- |
| A | `hktoss` | `34.64.53.250` | DNS only | Auto |

4. DNS 전파 후 VM에서 발급 스크립트를 실행합니다. 스크립트가 DNS와 VM IP 일치,
   로컬·외부 HTTP-01 경로를 먼저 검사한 후 인증서 발급과 HTTPS 전환까지 수행합니다.

```bash
cd /home/alphacatcher9/bambi-build
./scripts/issue-certificate.sh 실제-운영-수신-이메일@example.com
```

5. Cloudflare 프록시를 사용할 경우 발급 완료 후 Proxy status를 **Proxied(주황
   구름)** 로 변경하고 SSL/TLS encryption mode를 **Full (strict)** 로 설정합니다.
   Nginx가 이미 HTTP를 HTTPS로 전환하므로 Cloudflare의 추가 리다이렉트는 필수가
   아닙니다.

이후 배포 워크플로도 인증서 파일을 감지해 항상 `nginx.conf`를 선택합니다.

인증서와 ACME 계정은 VM의 `certbot/conf`에만 저장되며 Git과 배포 파일 복사에서
제외됩니다. 운영 전환 후에는 아래 응답을 확인합니다.

```bash
curl -I http://hktoss.elixirevo.com/
curl -fsS https://hktoss.elixirevo.com/api/health
curl -fsS https://hktoss.elixirevo.com/.well-known/oauth-authorization-server
docker compose --profile ops run --rm certbot certificates
```

## 인증서 자동 갱신

VM 사용자 crontab에 갱신 스크립트를 등록합니다. 스크립트는 Certbot 갱신 후
Nginx 설정을 검사하고 무중단 reload합니다.

```cron
17 3 * * * /home/alphacatcher9/bambi-build/scripts/renew-certificates.sh >> /home/alphacatcher9/bambi-certbot-renew.log 2>&1
```

등록 전 수동 검증:

```bash
cd /home/alphacatcher9/bambi-build
docker compose --profile ops run --rm certbot renew --dry-run
./scripts/renew-certificates.sh
```
