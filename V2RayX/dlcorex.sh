#!/bin/bash
VERSION="26.12.22"
RED='\033[0;31m'
GREEN='\033[0;32m'
BOLD='\033[1m'
NORMAL='\033[0m'

osArch=$(uname -m)
targetArch="${ARCHS:-$osArch}"
case "$targetArch" in
    *arm64*)
        coreArch="arm64"
        archName="arm64-v8a"
        ;;
    *x86_64*)
        coreArch="x86_64"
        archName="64"
        ;;
    *)
        coreArch="$osArch"
        if [[ "$coreArch" == "arm64" ]]; then
            archName="arm64-v8a"
        else
            archName="64"
        fi
        ;;
esac

cd "$SRCROOT"
existingVersion=""
existingArch=""
if [[ -f ./xray-core-bin/xray ]]; then
    archInfo=$(/usr/bin/lipo -info ./xray-core-bin/xray 2>/dev/null || true)
    if [[ "$archInfo" == *"architecture: arm64"* ]] || [[ "$archInfo" == *"are: arm64"* ]]; then
        existingArch="arm64"
    elif [[ "$archInfo" == *"architecture: x86_64"* ]] || [[ "$archInfo" == *"are: x86_64"* ]]; then
        existingArch="x86_64"
    fi

    if [[ "$existingArch" == "$coreArch" ]]; then
        if [[ -f ./xray-core-bin/.version ]]; then
            existingVersion=$(tr -d '[:space:]' < ./xray-core-bin/.version)
        elif [[ "$existingArch" == "$osArch" ]]; then
            output=$(./xray-core-bin/xray --version 2>/dev/null || true)
            existingVersion=$(printf '%s\n' "$output" | awk 'NR==1 {print $2}')
        fi
    fi
fi

if [[ "$VERSION" != "$existingVersion" ]] || [[ "$existingArch" != "$coreArch" ]]; then
    getCore=0
    [ -d "xray-core-bin" ] && rm -rf xray-core-bin
    mkdir -p xray-core-bin
    cd xray-core-bin
    if curl -f -s -L -o xray-macos.zip "https://github.com/XTLS/Xray-core/releases/download/v${VERSION}/Xray-macos-${archName}.zip" && unzip -o xray-macos.zip && [[ -f ./xray ]]; then
        getCore=1
    else
        if unzip -o ~/Downloads/xray-macos.zip; then
            if [[ -f ./xray ]]; then
                chmod +x ./xray
                output=$(./xray --version 2>/dev/null || true)
                existingVersion=$(printf '%s\n' "$output" | awk 'NR==1 {print $2}')
            elif [[ -f ./xray-macos/xray ]]; then
                chmod +x ./xray-macos/xray
                output=$(./xray-macos/xray --version 2>/dev/null || true)
                existingVersion=$(printf '%s\n' "$output" | awk 'NR==1 {print $2}')
                if [[ "$VERSION" == "$existingVersion" ]]; then
                    mv ./xray-macos/* ./
                fi
            else
                existingVersion=""
            fi
            echo "existingVersion ${existingVersion}"
            if [[ "$VERSION" != "$existingVersion" ]] || [[ ! -f ./xray ]]; then
                echo "${RED}xray-macos.zip in the Downloads folder does not contain version ${VERSION}."
                echo "下载文件夹里的xray-macos.zip不是${VERSION}版本。${NORMAL}"
                getCore=0
            else
                getCore=1
            fi
        else
            getCore=0
        fi
    fi
    if [[ $getCore == 0 ]]; then
        echo "${RED}download failed!"
        echo "Use whatever method you can think of, get xray-macos.zip of version ${VERSION} from xtls.github.io, and put it in the folder 'Downloads' and try this script again."
        echo "用你能想到任何办法，从 xtls.github.io 下载好${VERSION}版本的 xray-macos.zip，放在“下载”文件夹里面，然后再次运行这个脚本。${NORMAL}"
        exit 1
    fi
    chmod +x ./xray
    printf '%s\n' "$VERSION" > .version
    touch ./xray ./*.dat .version 2>/dev/null || true
    rm -rf xray-macos.zip xray-macos
else
    exit 0
fi
