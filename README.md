# Bambi Build

Bambi Build 관련 저장소입니다.

## Agent DB 배포 초기화

배포 워크플로는 최신 이미지를 받은 뒤 `agent-db`를 먼저 기동하고
`agent-db-init` one-shot 서비스를 실행합니다. 이 작업은 Agent API 이미지에 포함된
Migration과 개발 Seed를 적용하며, Migration 버전과 DB에 기록한 Seed Checksum이
이미 최신이면 해당 SQL을 건너뜁니다. 초기화가 실패하면 API와 Worker를 재기동하지
않고 배포를 실패 처리합니다.

VM에서 같은 초기화 경로를 수동으로 실행하려면 다음 명령을 사용합니다.

```bash
docker compose up -d agent-db
docker compose run --rm agent-db-init
```

## 외부 MCP Gateway

`mcp-server`는 Agent API 이미지에서 `python -m mcp_server.main`만 실행하는 전용
프로세스입니다. `agent-api`는 호스트 포트를 열지 않고 compose 내부에서 Service
API 요청만 받습니다. Nginx는 정확히 `/mcp`만 `mcp-server:8100`으로 전달하며
IP별 요청 제한을 적용합니다.

운영 배포 전에 공개 HTTPS origin과 MCP URL을 함께 설정해야 합니다.

1. VM의 `.env`: `MCP_SERVER_URL=https://<domain>/mcp`
2. VM의 `.env`: `OAUTH_ISSUER_URL=https://<domain>` 및
   `OAUTH_AUTHORIZATION_PAGE_URL=https://<domain>/oauth/authorize`
3. `bambi-service-web` GitHub Actions 변수:
   `NEXT_PUBLIC_MCP_SERVER_URL=https://<domain>/mcp`

Claude·ChatGPT UI는 `/.well-known/oauth-protected-resource`에서 OAuth issuer를 찾고,
`/.well-known/oauth-authorization-server`의 PKCE authorization/token/registration
endpoint를 사용합니다. 사용자는 서비스 웹에서 기존 계정으로 로그인해 `wiki:read`
권한을 승인합니다. 개발자·CLI용 기존 MCP API Key도 계속 사용할 수 있습니다.

현재 저장소는 TLS 인증서와 도메인을 소유하지 않습니다. Nginx 앞단의 HTTPS
Load Balancer 또는 Nginx 443 설정으로 공인 인증서를 적용한 뒤 공개해야 합니다.
배포 워크플로는 무인증 MCP 요청이 `401`인지 확인해 DNS·TLS·Nginx·MCP 프로세스
경로가 모두 연결됐는지 검증합니다.
