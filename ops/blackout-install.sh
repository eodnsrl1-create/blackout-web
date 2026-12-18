#!/bin/sh
# BLACKOUT NAS 자동 배포 1회 설치(OWNER, NAS SSH):
#   curl -fsSL https://eodnsrl1-create.github.io/blackout-web/ops/blackout-install.sh -o /tmp/blackout-install.sh && sudo sh /tmp/blackout-install.sh
# 하는 일: 갱신·감시 스크립트를 두고, GitHub 토큰을 화면에 안 보이게 받아 agent.env(600)에 적고, ghcr.io에 로그인하고,
# 예전 기록(server/data)을 /volume1/docker/blackout/data로 옮기고, 수동으로 만든 최신 이미지로 교체한다. 5분 감시는 명시적으로 켤 때만 동작한다.
# 다시 실행해도 된다(있는 토큰·기록·cron 줄은 그대로 둔다).
set -eu
[ "$(id -u)" = 0 ] || { echo "sudo로 실행하세요"; exit 2; }
ROOT=/volume1/docker/blackout; A="$ROOT/agent"; D="$ROOT/deploy"; LOG=/volume1/docker/ops_logs/blackout
P=https://eodnsrl1-create.github.io/blackout-web/ops; REPO=eodnsrl1-create/blackout; OWNER=eodnsrl1-create
mkdir -p "$A" "$D" "$ROOT/data" "$LOG"
curl -fsSL "$P/blackout-update.sh" -o /usr/local/bin/blackout-update && chmod 755 /usr/local/bin/blackout-update
curl -fsSL "$P/blackout-watch.sh" -o "$A/blackout-watch.sh" && chmod 700 "$A/blackout-watch.sh"
[ -f "$D/docker-compose.yml" ] || curl -fsSL "$P/docker-compose.yml" -o "$D/docker-compose.yml"

# 토큰: classic PAT, 권한 repo + read:packages (비공개 저장소의 실행 기록 조회와 이미지 받기).
if [ ! -s "$A/agent.env" ]; then
  printf 'GitHub 토큰(붙여넣기, 화면에 안 보임): '; stty -echo; read -r T; stty echo; echo
  umask 077; printf 'GH_TOKEN=%s\n' "$T" > "$A/agent.env"
fi
chmod 600 "$A/agent.env"; . "$A/agent.env"
printf '%s' "$GH_TOKEN" | docker login ghcr.io -u "$OWNER" --password-stdin >/dev/null || { echo "ghcr.io 로그인 실패 — 토큰 권한(read:packages) 확인"; exit 1; }

# 최신 성공 이미지로 처음 바꿔 끼운다. 실패하면 예전 수동 배포를 다시 띄운다.
LATEST=$(curl -fsS -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/$REPO/actions/workflows/server-image.yml/runs?event=workflow_dispatch&status=success&branch=main&per_page=1" \
  | sed -n 's/.*"head_sha": *"\([0-9a-f]\{7\}\).*/\1/p' | head -1)
[ -n "$LATEST" ] || { echo "GitHub에 성공한 server-image 실행이 아직 없음 — 첫 이미지가 생긴 뒤 다시 실행하세요"; exit 1; }
/usr/local/bin/blackout-update "$LATEST"

# 5분 감시(root). DSM이 /etc/crontab을 쓰므로 그 형식(탭, 사용자 칸)을 따른다.
LINE="*/5	*	*	*	*	root	sh $A/blackout-watch.sh"
grep -q "blackout-watch.sh" /etc/crontab || { printf '%s\n' "$LINE" >> /etc/crontab; (systemctl restart crond 2>/dev/null || synoservice --restart crond 2>/dev/null || true); }
echo "설치 완료:"; curl -s http://127.0.0.1:2569/health; echo
echo "기록: $LOG/update.log, $LOG/watch.log"
