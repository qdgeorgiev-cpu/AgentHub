#!/usr/bin/env python3
"""Update AltStore / SideStore apps.json source manifest with a newly built IPA release."""

import argparse
import datetime
import json
import os


def main() -> None:
    parser = argparse.ArgumentParser(description="Update SideStore/AltStore apps.json")
    parser.add_argument("--manifest", default="apps.json", help="Path to apps.json")
    parser.add_argument("--repo", required=True, help="GitHub owner/repo")
    parser.add_argument("--version", required=True, help="CFBundleShortVersionString")
    parser.add_argument("--build", required=True, help="CFBundleVersion")
    parser.add_argument("--tag", required=True, help="GitHub Release tag")
    parser.add_argument("--size", type=int, required=True, help="IPA size in bytes")
    parser.add_argument("--notes", default="", help="Release notes")
    args = parser.parse_args()

    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    icon_url = f"https://raw.githubusercontent.com/{args.repo}/main/AgentHub/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
    download_url = f"https://github.com/{args.repo}/releases/download/{args.tag}/AgentHub-unsigned.ipa"
    notes = args.notes.strip() or f"AgentHub v{args.version} (Build {args.build}) 自动构建发布。"

    new_version_entry = {
        "version": args.version,
        "buildVersion": args.build,
        "date": now_iso,
        "localizedDescription": notes,
        "downloadURL": download_url,
        "size": args.size,
        "minOSVersion": "16.0",
    }

    existing_versions = []
    if os.path.exists(args.manifest):
        try:
            with open(args.manifest, "r", encoding="utf-8") as f:
                old_data = json.load(f)
            old_apps = old_data.get("apps", [])
            if old_apps and isinstance(old_apps[0].get("versions"), list):
                existing_versions = [
                    v
                    for v in old_apps[0]["versions"]
                    if not (
                        str(v.get("version")) == str(args.version)
                        and str(v.get("buildVersion")) == str(args.build)
                    )
                ]
        except Exception:
            existing_versions = []

    versions = [new_version_entry] + existing_versions[:19]

    manifest = {
        "name": "AgentHub Official Source",
        "identifier": "com.agenthub.ios.source",
        "subtitle": "微信桌面风多开 AI 聚合 · 分屏广播 · 原生 API",
        "description": "AgentHub 官方 SideStore / AltStore 订阅源，自动同步最新构建版本，零付费权限依赖。",
        "iconURL": icon_url,
        "website": f"https://github.com/{args.repo}",
        "tintColor": "#4F46E5",
        "apps": [
            {
                "name": "AgentHub",
                "bundleIdentifier": "com.agenthub.ios",
                "developerName": "AgentHub",
                "subtitle": "微信风多开 AI 聚合 · 分屏对比 · 原生 API",
                "localizedDescription": (
                    "AgentHub 是一款零付费权限依赖的 iOS 原生 AI 聚合客户端：\n"
                    "• 微信电脑端风格左侧 AI 列表栏，支持 Hark / Muse / Pickle / Cue 及任意自定义网页 AI 多开常驻与复制多开\n"
                    "• 一问多答自适应分屏对比，兼容 React/Next.js 与富文本自动广播注入\n"
                    "• 零第三方 SDK 的 OpenAI 兼容 / Claude / Gemini 原生 SSE 流式对话与多模态识图\n"
                    "• 自签安全 Keychain 密钥存储与 Face ID 启动锁"
                ),
                "iconURL": icon_url,
                "tintColor": "#4F46E5",
                "category": "productivity",
                "versions": versions,
                "appPermissions": {
                    "entitlements": [],
                    "privacy": {
                        "NSCameraUsageDescription": "AgentHub 需要访问相机，用于在 AI 助手网页或原生对话中拍照上传图片。",
                        "NSMicrophoneUsageDescription": "AgentHub 需要访问麦克风，用于与 AI 助手进行语音对话或录音输入。",
                        "NSPhotoLibraryUsageDescription": "AgentHub 需要访问相册，用于选择图片发送给 AI 助手或支持多模态视觉的 API 模型。",
                        "NSPhotoLibraryAddUsageDescription": "AgentHub 需要保存图片权限，用于保存 AI 生成的图片到相册。",
                        "NSFaceIDUsageDescription": "AgentHub 使用面容 ID 保护您的 AI 对话记录与 API 配置隐私安全。",
                    },
                },
            }
        ],
        "news": [],
    }

    with open(args.manifest, "w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
        f.write("\n")

    print(f"Updated {args.manifest}: v{args.version} (build {args.build}), {args.size} bytes")


if __name__ == "__main__":
    main()
