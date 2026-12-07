#!/usr/bin/env bash
set -euo pipefail

# dev サーバー起動 + sync-likes 実行のラッパースクリプト
# appserver の Dagu DAG `siftly-sync-x-likes` から日次で起動される (#4512)。
# サーバは常駐させず、sync の実行中だけ起動して終了時に止める。
# Usage: PORT=3010 ./scripts/run-sync.sh -u <username> --cdp-url http://127.0.0.1:9222 [sync-likes options...]

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$PROJECT_ROOT"

# 案内行は既定で黙る。日次で叩く都合、成功時に読みたいのは
# sync-likes の取得件数と import 結果だけなので (#2489)。RUN_SYNC_VERBOSE=1 で従来どおり出す。
# エラー行は verbose によらず stderr へ出し続ける。
log() {
  [ "${RUN_SYNC_VERBOSE:-0}" = "1" ] && echo "[run-sync] $*"
  return 0
}

# appserver の 3000 番は serve が使っているので、DAG から PORT を渡す (#4512)
PORT="${PORT:-3000}"
HEALTH_URL="http://127.0.0.1:${PORT}/api/stats"
# sync-likes.ts は SIFTLY_URL で import 先を決める
export SIFTLY_URL="${SIFTLY_URL:-http://127.0.0.1:${PORT}}"
MAX_WAIT=60
STARTED_SERVER=false
SERVER_PID=""
DEV_LOG="/tmp/siftly-next-dev.log"

cleanup() {
  if [ "$STARTED_SERVER" = true ] && [ -n "$SERVER_PID" ]; then
    log "dev サーバーを停止します (PID: $SERVER_PID)"
    kill "$SERVER_PID" 2>/dev/null || true
    wait "$SERVER_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# Siftly が起動済みか確認。-f で 404 / 500 を未起動扱いにし、別サービスを誤認しない (#4512)
if curl -sf -o /dev/null "$HEALTH_URL" 2>/dev/null; then
  log "dev サーバーは既に起動中です"
else
  log "dev サーバーを起動します (log: $DEV_LOG)..."
  : > "$DEV_LOG"
  node_modules/.bin/next dev --hostname 127.0.0.1 --port "$PORT" >> "$DEV_LOG" 2>&1 &
  SERVER_PID=$!
  STARTED_SERVER=true

  # 起動完了をポーリングで待機
  elapsed=0
  while [ $elapsed -lt $MAX_WAIT ]; do
    if curl -sf -o /dev/null "$HEALTH_URL" 2>/dev/null; then
      log "dev サーバーが起動しました (${elapsed}秒)"
      break
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done

  if [ $elapsed -ge $MAX_WAIT ]; then
    echo "[run-sync] エラー: dev サーバーの起動がタイムアウトしました (${MAX_WAIT}秒)。dev サーバーログの末尾 50 行:" >&2
    echo "----- $DEV_LOG -----" >&2
    tail -n 50 "$DEV_LOG" >&2
    echo "--------------------" >&2
    exit 1
  fi
fi

# sync-likes.ts を実行（引数をそのままパススルー）
log "sync-likes を実行します..."
sync_exit=0
node_modules/.bin/tsx scripts/sync-likes.ts "$@" || sync_exit=$?
if [ $sync_exit -ne 0 ] && [ "$STARTED_SERVER" = true ] && [ -f "$DEV_LOG" ]; then
  echo "[run-sync] sync-likes が失敗しました (exit: $sync_exit)。dev サーバーログの末尾 50 行:" >&2
  echo "----- $DEV_LOG -----" >&2
  tail -n 50 "$DEV_LOG" >&2
  echo "--------------------" >&2
fi
[ $sync_exit -eq 0 ] && log "完了"
exit $sync_exit
