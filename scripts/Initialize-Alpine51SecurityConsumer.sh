#!/bin/sh
set -eu
test "$(uname -m)" = x86_64
. /etc/os-release
test "$ID" = alpine
case "$VERSION_ID" in 3.23|3.23.*) ;; *) exit 1 ;; esac
apk add --no-cache ca-certificates python3 dotnet8-sdk dotnet10-sdk icu-libs krb5-libs libgcc libintl libstdc++ libssl3 zlib
for alpine_forbidden_tool in gcc g++ cc c++ clang clang++ cmake ninja; do
  if command -v "$alpine_forbidden_tool"; then exit 9; fi
done
case "${1:-run}" in
  prepare) exit 0 ;;
  run) ;;
  *) exit 1 ;;
esac
python3 /repo-input/scripts/Invoke-Alpine51SecurityConsumer.py --repository /repo-input --input /input --output /work/consumer
