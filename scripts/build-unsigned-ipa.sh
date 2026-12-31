#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "Error: xcodegen 未安装。请先运行: brew install xcodegen"
  exit 1
fi

echo "==> 1. 使用 XcodeGen 生成工程..."
xcodegen generate

echo "==> 2. 编译 Release 真机无签名包..."
xcodebuild build \
  -project AgentHub.xcodeproj \
  -scheme AgentHub \
  -sdk iphoneos \
  -configuration Release \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  DEVELOPMENT_TEAM=""

APP_PATH="build/DerivedData/Build/Products/Release-iphoneos/AgentHub.app"
if [ ! -d "$APP_PATH" ]; then
  echo "Error: 未找到编译产物 $APP_PATH"
  exit 1
fi

echo "==> 3. 打包 AgentHub-unsigned.ipa..."
rm -rf build/ipa AgentHub-unsigned.ipa
mkdir -p build/ipa/Payload
cp -R "$APP_PATH" build/ipa/Payload/AgentHub.app
rm -rf build/ipa/Payload/AgentHub.app/_CodeSignature

(cd build/ipa && zip -r -y ../../AgentHub-unsigned.ipa Payload >/dev/null)

echo "✅ 构建完成: $ROOT_DIR/AgentHub-unsigned.ipa"
ls -lh "$ROOT_DIR/AgentHub-unsigned.ipa"
