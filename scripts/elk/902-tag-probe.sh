#!/bin/bash
set -u
check() {
  r=$1; t=$2
  code=$(curl -s -o /tmp/tag.json -m 10 -w '%{http_code}' "https://hub.docker.com/v2/repositories/library/$r/tags/$t")
  if [ "$code" = "200" ]; then
    sz=$(grep -o '"size":[0-9]*' /tmp/tag.json | head -1 | cut -d: -f2)
    echo "  OK   $r:$t  ($((sz/1024/1024)) MB)"
  else
    echo "  MISS $r:$t  ($code)"
  fi
}
for v in 8.15.3 8.17.3 8.19.0 7.17.25; do
  echo "[$v]"
  check elasticsearch $v
  check kibana $v
  check logstash $v
  check filebeat $v
done