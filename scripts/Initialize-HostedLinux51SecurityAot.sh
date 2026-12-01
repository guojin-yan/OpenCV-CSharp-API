#!/bin/bash
# Prefix the existing initializer with HTTPS and the measured runner root store.
set -euo pipefail
aot_bootstrap_ca=/tmp/opencv-aot-runner-ca.pem
base64 --decode > "$aot_bootstrap_ca" <<'OPENCV_AOT_RUNNER_CA'
__AOT_CA_BUNDLE_BASE64__
OPENCV_AOT_RUNNER_CA
if command -v apt-get >/dev/null; then
  for aot_source_file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
    if [ -f "$aot_source_file" ]; then
      sed -i \
        -e 's|http://archive.ubuntu.com/ubuntu|https://azure.archive.ubuntu.com/ubuntu|g' \
        -e 's|http://security.ubuntu.com/ubuntu|https://azure.archive.ubuntu.com/ubuntu|g' \
        -e 's|https://archive.ubuntu.com/ubuntu|https://azure.archive.ubuntu.com/ubuntu|g' \
        -e 's|https://security.ubuntu.com/ubuntu|https://azure.archive.ubuntu.com/ubuntu|g' \
        -e 's|http://ports.ubuntu.com/ubuntu-ports|https://ports.ubuntu.com/ubuntu-ports|g' \
        -e 's|http://deb.debian.org/debian|https://deb.debian.org/debian|g' \
        -e 's|http://security.debian.org/debian-security|https://security.debian.org/debian-security|g' \
        "$aot_source_file"
    fi
  done
  printf '%s\n' \
    'Acquire::https::CaInfo "/tmp/opencv-aot-runner-ca.pem";' \
    'APT::Update::Error-Mode "any";' \
    > /etc/apt/apt.conf.d/99opencv-aot-https-bootstrap
fi
aot_bootstrap_digest="$(sha256sum "$aot_bootstrap_ca")"
printf 'HOSTED_LINUX_AOT_HTTPS_BOOTSTRAP ca_sha256=%s\n' "${aot_bootstrap_digest%% *}"
