#!/bin/sh
# BLACKOUT 서버 한 줄 갱신(NAS): sudo blackout-update <커밋 7자리>
#   이미지 받기 → 유휴 상태 재확인 → 서버 정지·기록 백업 → 이미지 태그 교체 → /health에서 새 커밋 확인 → 실패하면 이전 이미지로 되돌림.
# 포트 2569만 다룬다. 2567·2568 컨테이너와 --remove-orphans는 건드리지 않는다.
set -eu
umask 077
SHA="${1:-}"; ROOT=/volume1/docker/blackout; F="$ROOT/deploy/docker-compose.yml"; LOG=/volume1/docker/ops_logs/blackout
case "$SHA" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;; *) echo "사용법: sudo blackout-update <커밋 7자리>"; exit 2 ;; esac
[ "$(id -u)" = 0 ] || { echo "sudo로 실행하세요"; exit 2; }
[ -f "$F" ] || { echo "compose 파일이 없음: $F (blackout-install 먼저)"; exit 2; }
LOCK="$ROOT/.manual-updating"
mkdir "$LOCK" || { echo "다른 갱신이 진행 중입니다"; exit 75; }
trap 'rmdir "$LOCK"' EXIT
OLD=$(sed -n 's/.*blackout-server:sha-\([0-9a-f]\{7\}\).*/\1/p' "$F" | head -1)
[ -n "$OLD" ] || { echo "이미지 줄을 못 찾음: $F"; exit 2; }
health() { curl -fsS --max-time 3 http://127.0.0.1:2569/health; }
up() { docker compose -f "$1" up -d --no-build server; }
ok() {
  for i in 1 2 3 4 5 6 7 8 9 10; do
    sleep 3
    state=$(health 2>/dev/null || true)
    case "$state" in "ok - "*"($1) - 기록 저장됨 - "*) return 0;; esac
  done
  return 1
}

# 최초 설치에서는 수동 compose를 사용 중일 수 있다. 출처가 다른 데이터로 덮어쓰지 않는다.
PREV="$F"; DATA="$ROOT/data"; PREV_VERSION="sha-$OLD"
if [ "$OLD" = 0000000 ]; then
  PREV="$ROOT/server/docker-compose.yml"
  DATA="$ROOT/server/data"
  PREV_VERSION=""
fi
running() { docker inspect -f '{{.State.Running}}' blackout-server; }
idle() {
  state=$(health) || return 1
  case "$state" in
    "ok - "*" - 기록 저장됨 - "*" rooms=0 clients=0") ;;
    *) echo "기록 또는 접속 상태를 확인하세요. 갱신 보류"; return 1 ;;
  esac
  current=$(printf '%s\n' "$state" | sed -n 's/^ok - [^ ]* (\([^)]*\)) - 기록 저장됨 - .*/\1/p')
  [ -n "$current" ] && [ "${PREV_VERSION:-$current}" = "$current" ] || return 1
  PREV_VERSION=$current
  [ "$(running)" = true ] && [ -d "$DATA" ] &&
    [ "$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/app/data"}}{{.Source}}{{end}}{{end}}' blackout-server)" = "$DATA" ]
}

fresh=false
if [ "$OLD" = 0000000 ] && ! docker inspect blackout-server >/dev/null 2>&1; then
  docker info >/dev/null
  [ ! -d "$DATA" ] || [ -z "$(ls -A "$DATA")" ] || { echo "기존 서버의 상태를 먼저 확인하세요"; exit 2; }
  fresh=true
fi
if [ "$OLD" = "$SHA" ]; then ok "sha-$OLD"; exit 0; fi
if ! "$fresh"; then idle || exit 75; fi
docker pull -q "ghcr.io/eodnsrl1-create/blackout-server:sha-$SHA" >/dev/null
mkdir -p "$LOG/db_backup"
B=$(mktemp -d "$LOG/db_backup/$(date +%Y%m%d_%H%M%S)_pre_$SHA.XXXXXX")
cp "$F" "$B/compose.yml"
rollback() {
  trap - EXIT INT TERM HUP
  set +e
  echo "실패 — 되돌리는 중 ($SHA → $OLD), 백업: $B"
  cp "$B/compose.yml" "$F"
  if "$fresh"; then
    docker stop -t 20 blackout-server >/dev/null 2>&1
  elif up "$PREV" && ok "$PREV_VERSION"; then
    echo "되돌림 완료 ($OLD)"
  else
    echo "되돌림 실패 — 수동 확인 필요"
  fi
  echo "$(date '+%F %T') $OLD -> $SHA FAILED" >> "$LOG/update.log"
  rmdir "$LOCK"
  exit 1
}

if [ "$OLD" = 0000000 ]; then
  mkdir -p "$ROOT/data"
  [ -z "$(ls -A "$ROOT/data")" ] || { echo "새 기록 경로가 비어 있지 않습니다"; exit 2; }
fi
if "$fresh"; then
  if docker inspect blackout-server >/dev/null 2>&1; then exit 75; fi
  trap rollback EXIT INT TERM HUP
else
  [ -f "$PREV" ] || exit 2
  idle || exit 75
  trap rollback EXIT INT TERM HUP
  docker stop -t 20 blackout-server >/dev/null
  [ "$(running)" = false ]
  cp -a "$DATA" "$B/data"
  if [ "$OLD" = 0000000 ]; then cp -a "$B/data/." "$ROOT/data/"; fi
fi
if [ "$OLD" = 0000000 ]; then chown -R 1000:1000 "$ROOT/data"; fi
sed -i "s/blackout-server:sha-$OLD/blackout-server:sha-$SHA/" "$F"
up "$F"
ok "sha-$SHA"
trap - INT TERM HUP
trap 'rmdir "$LOCK"' EXIT
echo "성공: $OLD → $SHA"; echo "$state"
echo "$(date '+%F %T') $OLD -> $SHA ok" >> "$LOG/update.log"
# 백업 부모 폴더는 지우지 않는다. 이 스크립트가 만든 백업만 30일 뒤 정리한다.
find "$LOG/db_backup" -mindepth 1 -maxdepth 1 -type d -name '*_pre_*' -mtime +30 -exec rm -rf {} +
