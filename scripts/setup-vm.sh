#!/usr/bin/env bash
# GCP Ubuntu 22.04 VM 최초 세팅: swap + Docker + compose plugin
# 사용:  bash setup-vm.sh   (VM에 SSH 접속 후 실행)
set -euo pipefail

echo "▶ 1/4  시스템 업데이트"
sudo apt-get update -y
sudo apt-get upgrade -y

echo "▶ 2/4  swap 4GB (메모리 스파이크 OOM 방지)"
if ! sudo swapon --show | grep -q '/swapfile'; then
  sudo fallocate -l 4G /swapfile
  sudo chmod 600 /swapfile
  sudo mkswap /swapfile
  sudo swapon /swapfile
  echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab
else
  echo "  (이미 swap 있음 — 건너뜀)"
fi

echo "▶ 3/4  Docker 공식 저장소 설치"
sudo apt-get install -y ca-certificates curl gnupg git
sudo install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
sudo chmod a+r /etc/apt/keyrings/docker.gpg
echo \
  "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
  $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt-get update -y
sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

echo "▶ 4/4  현재 사용자를 docker 그룹에 추가 (sudo 없이 docker)"
sudo usermod -aG docker "$USER"

echo
echo "✅ 완료!"
docker --version
docker compose version
echo
echo "⚠️  docker 그룹 적용을 위해 지금 'exit' 후 다시 SSH 접속하세요."
