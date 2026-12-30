#!/bin/bash
set -euo pipefail
# Pin the offline fallback independently of the runtime update channel.
version=26.12.22
case "${ARCHS:-$(uname -m)}" in
    *arm64*)
        arch=arm64-v8a
        archive=c3557df4142391c5d10e9f05ef35bd7ed5ea0bb6e6d847eeb03ec350db2f130d
        binary=382a6da7ba6f36ae88bc2e44bc72d2cf2d22c5f8d18e5f7473bc8121b214afad ;;
    *x86_64*)
        arch=64
        archive=feb840618e02b5df981a920f19b00222c5ff939dfde8e56ac2f7b2cf5a91e6da
        binary=139ea095c50636b6a6e15a06d0370adf1840a30be0dfc0d9962e248ad095e2c3 ;;
    *) exit 1 ;;
esac
verify() {
    (cd "$1" && /usr/bin/shasum -a 256 -c - >/dev/null <<EOF
$binary  xray
0e5380f9386523be10408024796895cf020c723f5983beb16776ea6db697ed6a  geoip.dat
4abb2103fb786456108124e82271ea99ca6f9dd109937f33e7181da614f295ba  geosite.dat
EOF
    )
}
cd "$SRCROOT"
if [[ -x xray-core-bin/xray ]] && verify xray-core-bin; then exit 0; fi
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 -o "$stage/core.zip" \
    "https://github.com/XTLS/Xray-core/releases/download/v$version/Xray-macos-$arch.zip"
printf '%s  %s\n' "$archive" "$stage/core.zip" | /usr/bin/shasum -a 256 -c -
/usr/bin/unzip -q "$stage/core.zip" xray geoip.dat geosite.dat -d "$stage"
verify "$stage"
mkdir -p xray-core-bin
chmod 755 "$stage/xray"
mv -f "$stage"/{xray,geoip.dat,geosite.dat} xray-core-bin/
