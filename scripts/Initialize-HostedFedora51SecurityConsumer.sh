#!/bin/sh
set -eu
test "$(uname -m)" = x86_64
. /etc/os-release
test "$ID:$VERSION_ID" = fedora:44
dnf -y --setopt=install_weak_deps=False install ca-certificates python3 dotnet-sdk-8.0 dotnet-sdk-10.0 libicu krb5-libs libgcc libstdc++ openssl-libs zlib-ng-compat
for fedora_security_tool in gcc g++ cc c++ clang clang++ cmake ninja; do
  if command -v "$fedora_security_tool"; then exit 9; fi
done
python3 /kit/source/scripts/HostedFedora51Security.py consume --output /work
