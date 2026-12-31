---
title: 从源码构建
description: "用主分支源码构建 Mac 应用，再用独立资料库试写一条手记。只想运行跨平台测试，可以直接看测试与贡献。"
---

用主分支源码构建 Mac 应用，再用独立资料库试写一条手记。只想运行跨平台测试，可以直接看[测试与贡献](../contribute/)。

## 准备工具

建议使用搭载 Apple 芯片的 Mac，运行 macOS 26 或更高版本。打开应用需要已设置的触控 ID。安装完整版 Xcode、Git、Python 3.11、Go 1.27.3 或更高版本、Node.js 24 和 npm。

在构建用的终端检查工具版本。Xcode 装在其他位置时，请相应调整第一行。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcodebuild -version
xcrun --sdk macosx --show-sdk-version
python3.11 --version
go version
node --version
npm --version
```

首次构建需要访问 GitHub、npm、PyPI 和 Go 模块源。脚本会获取固定版本的 AgentsView，并按[依赖清单](https://github.com/2049lab/PersonOS/blob/main/Mac/Kristal/requirements.txt)准备本机检索环境。

## 构建应用

使用 Git 克隆，保留主仓记录的 Hub 子模块版本。以下命令使用临时签名，无需开发者证书。小组件只提供快捷入口。

```sh
git clone --recurse-submodules https://github.com/2049lab/PersonOS.git
cd PersonOS
PERSONOS_SIGN_IDENTITY=- Scripts/build.sh
```

[构建脚本](https://github.com/2049lab/PersonOS/blob/main/Scripts/build.sh)成功后会输出以 `.build/PersonOS.app` 结尾的路径。若遇到 `Hub revision mismatch`，先保存 Hub 中的改动，再在主仓根目录运行 `git submodule update --init -- Hub`，然后重新构建。

## 在独立资料库试用

**直接打开开发版会使用预览版的资料库。** 第一次调试建议先制作独立体验版。下面的目标路径必须尚未占用。

```sh
mkdir -p "$HOME/Applications"
app="$HOME/Applications/PersonOS 体验版.app"
Scripts/build-separate.sh "$app" && open "$app"
```

[体验版脚本](https://github.com/2049lab/PersonOS/blob/main/Scripts/build-separate.sh)会检查资料库，成功时输出 `Independent local library verified`。写一条「北窗温室每周六上午浇水」，退出并重新打开同一个体验版，搜索「北窗温室」应能找回原文。

体验版支持手记和手动导入，停用全局快捷键、浏览器注册、AI 客户端接入和跨设备同步。每次新建体验版都会分配独立目录 `~/Library/Application Support/PersonOS Libraries/<uuid>/`。移除应用后目录仍保留。同一系统用户的文件权限仍然有效。
