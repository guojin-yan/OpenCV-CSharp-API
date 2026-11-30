#!/bin/sh
set -eu

for variable_name in LIFECYCLE_REFRESH_RID LIFECYCLE_REFRESH_PROFILE LIFECYCLE_REFRESH_OPENCV_VERSION LIFECYCLE_REFRESH_PACKAGE_VERSION; do
  eval "variable_value=\${$variable_name:-}"
  test -n "$variable_value" || { echo "Missing $variable_name" >&2; exit 1; }
done

case "$LIFECYCLE_REFRESH_PROFILE" in
  full) expected_elf_count=18; expected_opencv_count=17 ;;
  mini) expected_elf_count=7; expected_opencv_count=6 ;;
  *) echo 'Unsupported candidate profile' >&2; exit 1 ;;
esac

case "$LIFECYCLE_REFRESH_RID" in
  alpine.3.23-x64)
    expected_distro=alpine
    expected_version=3.23
    apk add --no-cache binutils ca-certificates curl dotnet10-sdk dotnet8-sdk icu-libs krb5-libs libgcc libintl libstdc++ libssl3 tar unzip zlib
    powershell_archive_name=powershell-7.4.17-linux-musl-x64.tar.gz
    powershell_archive_sha256=143a1de65ea320c36a0b4bd1808fe65561e5ab12fd66d5f63f78b0b3d66b4397
    ;;
  fedora.44-x64)
    expected_distro=fedora
    expected_version=44
    dnf -y --setopt=install_weak_deps=False install binutils ca-certificates curl dotnet-sdk-10.0 dotnet-sdk-8.0 libicu libunwind openssl-libs tar gzip unzip zlib
    dnf clean all
    powershell_archive_name=powershell-7.4.17-linux-x64.tar.gz
    powershell_archive_sha256=dcfe6060fc86abcb859ce1f8f80843ce50bab0585396de56380ed9f25176ac6d
    ;;
  *) echo 'Unsupported candidate RID' >&2; exit 1 ;;
esac
. /etc/os-release
test "$ID" = "$expected_distro"
case "$VERSION_ID" in "$expected_version"|"$expected_version".*) ;; *) exit 1 ;; esac
test "$(uname -m)" = x86_64
# The consumer receives only the repository and downloaded packages. Native
# search paths must be supplied by NuGet's selected runtime assets.
test -z "${LD_LIBRARY_PATH:-}"
test -z "${OPENCV_RUNTIME_ROOT:-}"

powershell_archive="/tmp/$powershell_archive_name"
powershell_url="https://github.com/PowerShell/PowerShell/releases/download/v7.4.17/$powershell_archive_name"
export powershell_archive powershell_url
curl --fail --silent --show-error --location --retry 4 --range 0-0 \
  --dump-header /tmp/powershell.headers --output /dev/null "$powershell_url"
powershell_asset_size="$(grep -i '^content-range: bytes 0-0/' /tmp/powershell.headers | tail -n 1 | sed 's#^.*/##;s/\r$//')"
case "$powershell_asset_size" in ''|*[!0-9]*) echo 'Pinned PowerShell asset size unavailable' >&2; exit 1 ;; esac
parallel_chunk_size=$(((powershell_asset_size + 7) / 8))
for chunk_index in 0 1 2 3 4 5 6 7; do
  chunk_start=$((chunk_index * parallel_chunk_size))
  test "$chunk_start" -lt "$powershell_asset_size" || break
  chunk_end=$((chunk_start + parallel_chunk_size - 1))
  if [ "$chunk_end" -ge "$powershell_asset_size" ]; then chunk_end=$((powershell_asset_size - 1)); fi
  printf '%s %s %s\n' "$chunk_index" "$chunk_start" "$chunk_end"
done | xargs -n 3 -P 8 sh -c '
  curl --fail --silent --show-error --location --retry 4 --retry-delay 2 \
    --range "$2-$3" --output "$powershell_archive.part.$1" "$powershell_url"
  test "$(wc -c < "$powershell_archive.part.$1" | tr -d "[:space:]")" -eq "$(( $3 - $2 + 1 ))"
' candidate-consumer-powershell
: > "$powershell_archive"
for chunk_index in 0 1 2 3 4 5 6 7; do cat "$powershell_archive.part.$chunk_index" >> "$powershell_archive"; done
printf '%s  %s\n' "$powershell_archive_sha256" "$powershell_archive" | sha256sum -c -
mkdir -p /opt/powershell
tar -xzf "$powershell_archive" -C /opt/powershell
chmod +x /opt/powershell/pwsh
ln -s /opt/powershell/pwsh /usr/local/bin/pwsh
test "$(pwsh -NoProfile -Command '$PSVersionTable.PSVersion.ToString()' | tr -d '\r')" = 7.4.17

mkdir -p /evidence
{
  echo "LIFECYCLE_REFRESH_CONSUMER_CONTAINER rid=$LIFECYCLE_REFRESH_RID distro=$ID version=$VERSION_ID arch=$(uname -m) powershell=7.4.17 powershell_sha256=$powershell_archive_sha256"
  dotnet --info
  dotnet --list-runtimes
} > /evidence/container-toolchain.log
cat /evidence/container-toolchain.log
dotnet --list-runtimes | grep -q '^Microsoft.NETCore.App 8[.]'
dotnet --list-runtimes | grep -q '^Microsoft.NETCore.App 10[.]'

artifact_root=/workspace/artifacts/lifecycle-refresh-consumer
package_dir="$artifact_root/nupkg-$LIFECYCLE_REFRESH_RID-$LIFECYCLE_REFRESH_PROFILE"
test "$(find "$package_dir" -maxdepth 1 -name '*.nupkg' -type f | wc -l)" -eq 1
package_path="$(find "$package_dir" -maxdepth 1 -name '*.nupkg' -type f)"
unzip -q "$package_path" -d /tmp/candidate-package
native_dir="/tmp/candidate-package/runtimes/$LIFECYCLE_REFRESH_RID/native"
test -d "$native_dir"
opencv_elf_soversion="$(sh /workspace/scripts/Get-OpenCvElfSoversion.sh "$LIFECYCLE_REFRESH_OPENCV_VERSION")"
elf_count=0
for elf in "$native_dir/libJYPPX.OpenCV.Native.so" "$native_dir"/libopencv_*.so."$LIFECYCLE_REFRESH_OPENCV_VERSION"; do
  test -f "$elf"
  readelf -h "$elf" | grep -q 'Machine:.*X86-64'
  dynamic_paths="$(readelf -d "$elf" | grep -E '\((RPATH|RUNPATH)\)' || true)"
  printf '%s\n' "$dynamic_paths" | grep -Fq '$ORIGIN'
  if printf '%s\n' "$dynamic_paths" | grep -Eq '(\[|:)(/[A-Za-z0-9]|[A-Za-z]:)'; then
    echo "Producer search path in $elf" >&2; exit 1
  fi
  dependencies="$(ldd "$elf" 2>&1)" || { printf '%s\n' "$dependencies" >&2; exit 1; }
  if printf '%s\n' "$dependencies" | grep -Eq 'not found|Error loading|Error relocating'; then
    printf '%s\n' "$dependencies" >&2; exit 1
  fi
  elf_count=$((elf_count + 1))
done
test "$elf_count" -eq "$expected_elf_count"
direct_opencv_dependencies="$(readelf -d "$native_dir/libJYPPX.OpenCV.Native.so" | grep NEEDED | grep -c "libopencv_.*[.]so[.]${opencv_elf_soversion}]")"
test "$direct_opencv_dependencies" -eq "$expected_opencv_count"
echo "LIFECYCLE_REFRESH_CONSUMER_ELF_OK profile=$LIFECYCLE_REFRESH_PROFILE files=$elf_count origin=$elf_count producer_paths=0 direct_opencv=$direct_opencv_dependencies missing_dependencies=0" > /evidence/package-elf.log
cat /evidence/package-elf.log

for framework in net8.0 net10.0; do
  consumer_log="/evidence/native-consumer-$framework.log"
  if ! pwsh -NoProfile -File /workspace/scripts/Test-GitHubPackConsumerRestoreSurface.ps1 \
    -ArtifactRoot "$artifact_root" \
    -ExpectedPackageVersion "$LIFECYCLE_REFRESH_PACKAGE_VERSION" \
    -ExpectedSyntheticRuntimeInputs false \
    -SelectedRid "$LIFECYCLE_REFRESH_RID" \
    -SelectedRuntimeProfile "$LIFECYCLE_REFRESH_PROFILE" \
    -RuntimePackageMatrix packaging/runtime/runtime-lifecycle-refresh-matrix.json \
    -OpenCvVersion "$LIFECYCLE_REFRESH_OPENCV_VERSION" \
    -ConsumerTargetFramework "$framework" \
    -RunNativeSmoke > "$consumer_log" 2>&1; then
    cat "$consumer_log"; exit 1
  fi
  cat "$consumer_log"
  grep -q "TARGETED_NATIVE_SMOKE_OK .*profile=$LIFECYCLE_REFRESH_PROFILE" "$consumer_log"
  grep -Fq 'GitHub pack consumer restore guard passed.' "$consumer_log"
done
