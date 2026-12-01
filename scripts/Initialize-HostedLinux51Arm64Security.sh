#!/bin/bash
set -euo pipefail
security_role="$1"
security_repo="$2"
test "$(uname -m)" = aarch64
. /etc/os-release
if command -v apt-get >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get -o Acquire::Retries=3 update
  case "$ID:$VERSION_ID" in
    ubuntu:22.04) security_icu=libicu70 ;;
    debian:12) security_icu=libicu72 ;;
    *) exit 1 ;;
  esac
  apt-get -o Acquire::Retries=3 install -y --no-install-recommends ca-certificates curl python3 tar gzip git "$security_icu" libssl3 libunwind8 libgssapi-krb5-2 libstdc++6 zlib1g
  if [ "$security_role" = produce ]; then
    test "$ID:$VERSION_ID" = ubuntu:22.04
    apt-get -o Acquire::Retries=3 install -y --no-install-recommends build-essential cmake ninja-build git libeigen3-dev nasm binutils
  else
    test "$security_role" = consume
  fi
elif [ "$ID:$VERSION_ID:$security_role" = fedora:44:consume ]; then
  dnf -y --setopt=install_weak_deps=False install ca-certificates curl python3 tar gzip git libicu openssl-libs libunwind krb5-libs libstdc++ zlib-ng-compat
else
  exit 1
fi
git config --global --add safe.directory "$security_repo"
python3 "$security_repo/scripts/HostedLinux51Security.py" install --architecture arm64 --repository "$security_repo"
export DOTNET_ROOT=/opt/dotnet
export PATH=/opt/dotnet:/opt/powershell:$PATH
export DOTNET_CLI_TELEMETRY_OPTOUT=1
export DOTNET_NOLOGO=1
export DOTNET_MULTILEVEL_LOOKUP=0
if [ "$security_role" = consume ]; then
  for security_forbidden in gcc g++ clang clang++ cc c++ cmake ninja; do
    if command -v "$security_forbidden"; then exit 9; fi
  done
fi
python3 "$security_repo/scripts/HostedLinux51Security.py" "$security_role" --architecture arm64 --repository "$security_repo" --output /work
