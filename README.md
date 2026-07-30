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
