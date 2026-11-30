#!/bin/bash
set -euo pipefail
aot_role="$1"
aot_architecture="$2"
. /etc/os-release
case "$aot_architecture:$(uname -m)" in
  x64:x86_64|arm64:aarch64) ;;
  *) echo 'Expected native AOT architecture' >&2; exit 1 ;;
esac
if command -v apt-get >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get -o Acquire::Retries=3 update
  if [ "$aot_role" = producer ]; then
    test "$ID:$VERSION_ID" = ubuntu:22.04
    apt-get -o Acquire::Retries=3 install -y --no-install-recommends ca-certificates curl python3 clang build-essential zlib1g-dev binutils libicu70 libssl3 libunwind8 libgssapi-krb5-2 tar gzip
    case "$aot_architecture" in
      x64) aot_sdk_sha512=51c8b999af9e8dd9998c9edc5944e19a90788862068acd38694e098889054ce8c23d4f0c5cccfa16bf187d044562359e5ee69a9f8ad0bbe913ba90311fbce25b ;;
      arm64) aot_sdk_sha512=58ace73ced6b4360754689a686bdfb8a317f4da6cb8bb416dbc7d0ba9f47e43e3c09f5eb1f1a1cfaacbd10df9558da4882bf2a5e195d6ab56a02c1f9f76102ed ;;
    esac
    curl --proto '=https' --tlsv1.2 --retry 3 -fsSL "https://builds.dotnet.microsoft.com/dotnet/Sdk/10.0.401/dotnet-sdk-10.0.401-linux-$aot_architecture.tar.gz" -o /tmp/aot-sdk.tar.gz
    printf '%s  %s\n' "$aot_sdk_sha512" /tmp/aot-sdk.tar.gz | sha512sum -c -
    mkdir -p /opt/dotnet
    tar -xzf /tmp/aot-sdk.tar.gz -C /opt/dotnet
  elif [ "$aot_role" = consumer ]; then
    case "$ID:$VERSION_ID" in ubuntu:22.04|debian:12|debian:12.*) ;; *) exit 1 ;; esac
    apt-get -o Acquire::Retries=3 install -y --no-install-recommends ca-certificates python3 libstdc++6 libssl3 zlib1g
  else
    exit 1
  fi
elif [ "$ID:$VERSION_ID:$aot_role" = fedora:44:consumer ]; then
  dnf -y --setopt=install_weak_deps=False install ca-certificates python3 libstdc++ openssl-libs zlib-ng-compat
else
  echo 'Unexpected AOT distribution/role' >&2
  exit 1
fi
printf 'HOSTED_LINUX_AOT_CONTAINER_READY role=%s architecture=%s distro=%s version=%s\n' "$aot_role" "$aot_architecture" "$ID" "$VERSION_ID"
