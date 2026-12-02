#!/bin/sh
set -eu
test "$(uname -m)" = x86_64
. /etc/os-release
test "$ID" = alpine
case "$VERSION_ID" in 3.23|3.23.*) ;; *) exit 1 ;; esac
apk add --no-cache ca-certificates python3 dotnet8-sdk dotnet10-sdk icu-libs krb5-libs libgcc libintl libstdc++ libssl3 zlib
for alpine_security_tool in gcc g++ cc c++ clang clang++ cmake ninja; do
  if command -v "$alpine_security_tool"; then exit 9; fi
done
python3 /kit/source/scripts/HostedAlpine51Security.py consume --output /work
