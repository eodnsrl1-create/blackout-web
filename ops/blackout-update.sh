#!/bin/sh
# BLACKOUT 서버 한 줄 갱신(NAS): sudo blackout-update <커밋 7자리>
#   기록 백업 → 이미지 태그 교체 → pull/up(이 서비스만) → /health에서 새 커밋 확인 → 실패하면 이전 이미지로 되돌림.
# 포트 2569만 다룬다. 2567·2568 컨테이너와 --remove-orphans는 건드리지 않는다.
set -u
SHA="${1:-}"; ROOT=/volume1/docker/blackout; F="$ROOT/deploy/docker-compose.yml"; LOG=/volume1/docker/ops_logs/blackout
case "$SHA" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;; *) echo "사용법: sudo blackout-update <커밋 7자리>"; exit 2 ;; esac
[ "$(id -u)" = 0 ] || { echo "sudo로 실행하세요"; exit 2; }
[ -f "$F" ] || { echo "compose 파일이 없음: $F (blackout-install 먼저)"; exit 2; }
OLD=$(sed -n 's/.*blackout-server:sha-\([0-9a-f]\{7\}\).*/\1/p' "$F" | head -1)
[ -n "$OLD" ] || { echo "이미지 줄을 못 찾음: $F"; exit 2; }
health() { curl -s --max-time 3 http://127.0.0.1:2569/health; }
[ "$OLD" = "$SHA" ] && { echo "이미 sha-$SHA 입니다"; health; echo; exit 0; }
# 새 이미지를 먼저 받아 둔다. 못 받으면 아무것도 바꾸지 않는다.
docker pull -q "ghcr.io/eodnsrl1-create/blackout-server:sha-$SHA" >/dev/null 2>&1 || { echo "이미지를 받지 못함: sha-$SHA (ghcr 로그인 확인)"; exit 1; }
STAMP=$(date +%m%d_%H%M); B="$LOG/db_backup/${STAMP}_pre_${SHA}"
mkdir -p "$B" "$ROOT/data" && cp -a "$ROOT/data/." "$B/" || { echo "백업 실패 — 중단"; exit 1; }
sed -i "s/blackout-server:sha-$OLD/blackout-server:sha-$SHA/" "$F"
up() { docker compose -f "$F" up -d server >/dev/null 2>&1; }
ok() { for i in 1 2 3 4 5 6 7 8 9 10; do sleep 3; health | grep -q "sha-$1" && return 0; done; return 1; }
if up && ok "$SHA"; then
  echo "성공: $OLD → $SHA"; health; echo
  echo "$(date '+%F %T') $OLD -> $SHA ok" >> "$LOG/update.log"
else
  echo "실패 — 되돌리는 중 ($SHA → $OLD)"; sed -i "s/blackout-server:sha-$SHA/blackout-server:sha-$OLD/" "$F"; up
  ok "$OLD" && echo "되돌림 완료 ($OLD)" || echo "되돌림도 실패 — 개발에 알려 주세요 (백업: $B)"
  echo "$(date '+%F %T') $OLD -> $SHA FAILED, rolled back" >> "$LOG/update.log"; exit 1
fi
# 오래된 백업은 30일 뒤 지운다.
find "$LOG/db_backup" -maxdepth 1 -type d -mtime +30 -exec rm -rf {} + 2>/dev/null
exit 0
