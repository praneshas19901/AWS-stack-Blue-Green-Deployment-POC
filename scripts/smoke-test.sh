#!/bin/sh
# Check that the standby color answers on the ALB test listener.
# Usage: smoke-test.sh URL EXPECTED_COLOR
set -eu

URL="$1"
EXPECTED="${2:-}"
ATTEMPTS="${ATTEMPTS:-30}"
SLEEP_SECONDS="${SLEEP_SECONDS:-10}"

i=1
while [ "$i" -le "$ATTEMPTS" ]; do
  BODY=$(curl -fsS --max-time 10 "$URL" 2>/dev/null || true)
  if [ -n "$BODY" ]; then
    if [ -z "$EXPECTED" ] || echo "$BODY" | grep -q "\"color\":\"$EXPECTED\""; then
      echo "SMOKE OK $URL -> $BODY"
      exit 0
    fi
    echo "attempt $i: wrong color. body=$BODY"
  else
    echo "attempt $i: no response from $URL"
  fi
  i=$((i + 1))
  sleep "$SLEEP_SECONDS"
done

echo "SMOKE FAILED $URL after $ATTEMPTS attempts"
exit 1
