#!/bin/sh
# BLACKOUT NAS 감시: 5분마다 root cron이 부른다(blackout-install이 등록).
# GitHub의 server-image 워크플로가 main에서 마지막으로 성공한 커밋이 지금 이미지와 다르면 blackout-update를 부른다.
# 토큰은 agent.env(chmod 600)에만 있다.
set -u
A=/volume1/docker/blackout/agent; F=/volume1/docker/blackout/deploy/docker-compose.yml; LOG=/volume1/docker/ops_logs/blackout
# 자동 전환은 운영자가 이 파일을 생성한 경우에만 허용한다.
[ -f "$A/auto-update.enabled" ] || exit 0
. "$A/agent.env" || exit 2   # GH_TOKEN
REPO=eodnsrl1-create/blackout
mkdir -p "$LOG"; exec 9>"$A/.lock"; if command -v flock >/dev/null; then flock -n 9 || exit 0; fi
LATEST=$(curl -fsS --max-time 20 -H "Authorization: Bearer $GH_TOKEN" -H "Accept: application/vnd.github+json" \
  "https://api.github.com/repos/$REPO/actions/workflows/server-image.yml/runs?event=workflow_dispatch&status=success&branch=main&per_page=1" \
  | sed -n 's/.*"head_sha": *"\([0-9a-f]\{7\}\).*/\1/p' | head -1)
CUR=$(sed -n 's/.*blackout-server:sha-\([0-9a-f]\{7\}\).*/\1/p' "$F" | head -1)
[ -n "$LATEST" ] || { echo "$(date '+%F %T') GitHub 조회 실패" >> "$LOG/watch.log"; exit 0; }
[ "$LATEST" = "$CUR" ] && exit 0
# 같은 커밋으로 계속 실패하면 5분마다 되풀이하지 않는다(다음 커밋이 오면 다시 시도).
[ "$(cat "$A/.failed" 2>/dev/null)" = "$LATEST" ] && exit 0
if /usr/local/bin/blackout-update "$LATEST" >> "$LOG/watch.log" 2>&1; then
  rm -f "$A/.failed"
elif [ "$?" -ne 75 ]; then
  # 이용 중이거나 잠금이 걸린 경우에는 다음 감시 때 다시 확인한다.
  echo "$LATEST" > "$A/.failed"
fi
exit 0
