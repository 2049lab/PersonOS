Save pages, selections and screenshots from Chrome to your Mac. Clipping works offline without a PersonOS account or a paired host.

## Downloads

{{downloads}}

**Homebrew** · `brew install --cask 2049lab/tap/personos` installs the current Mac release. Use the DMG above for this exact version.

The Mac app is signed and notarized. The extension ZIP requires Developer mode. Chrome Web Store review was pending at release.

## Highlights

- **Chrome** — Add a note or a tag before saving. Search up to 50 recent clips in the side panel or open the full library on your Mac.
- **Mac** — Browse collectors by category, check for updates and manage file imports separately from connected accounts.

## Upgrade notes

- **Mac** — Back up your library before upgrading. Preview and development builds share the same data. Skip the Mac install only if you already installed the signed app from this release. A source build with the same build number may use a different extension ID.
- **Chrome** — The extension follows Chrome’s language, with Simplified Chinese and English support. Automatic saving is off by default. Ordinary browsing is never logged.
- **Sync** — These downloads save clips locally. Cross-device clip sync requires a separate compatible PersonOS Node installation.
- **Switching to the store** — Manual installs receive no store updates. Remove the unpacked copy before installing from the store. This clears extension settings and logs. Clips saved on your Mac remain in the library.

<details>
<summary><strong>Installation · Mac and Chrome</strong></summary>

1. Quit PersonOS, drag the app to Applications and eject the disk image. Open PersonOS from Applications and unlock with Touch ID.
2. The Mac interface is in Simplified Chinese. Go to **连接器 → 浏览器剪藏 → 连接设置** (Connectors → Browser clips → Connection settings). Allow access and click **安装到 Chrome** (Install in Chrome) to register the connector. If the store page is unavailable, close that tab.
3. Extract the ZIP to a folder you can keep. Open `chrome://extensions`, turn on **Developer mode**, click **Load unpacked** and choose the folder containing `manifest.json`. For Dia, register its connector separately and use its extension manager.
4. Open a webpage and select some text. Click PersonOS, check **More → Connected**, then click **Save**.

</details>

<details>
<summary><strong>简体中文 · 下载与安装</strong></summary>

[Mac 安装包 · {{version_zh}}]({{mac_url}}) · [Chrome 扩展 · {{chrome_version}}]({{chrome_url}})

Homebrew 用户可用 `brew install --cask 2049lab/tap/personos` 安装当前推荐版。需要本页指定版本时请下载上方 DMG。

适用于 Apple 芯片 Mac、macOS 26 及以上、触控 ID 和 Chrome {{chrome_minimum}} 及以上版本。Mac 应用已签名并通过 Apple 公证。预览版和开发版共用资料库，升级前请先备份。已从本页安装签名版的用户可从第 2 步开始。相同构建号的源码版可能只支持开发用的扩展 ID。

1. 退出 PersonOS，将应用拖入「应用程序」，推出磁盘映像，再打开应用并用触控 ID 解锁。
2. 在「连接器 → 浏览器剪藏 → 连接设置」允许访问，点击「安装到 Chrome」注册本机连接器。商店页暂不可用时可关闭该标签页。
3. 将 ZIP 解压到固定目录。在 `chrome://extensions` 开启「开发者模式」，点击「加载已解压的扩展程序」，选择包含 `manifest.json` 的文件夹。Dia 需单独注册并在其扩展管理页加载。
4. 打开网页，选中文字，点击 PersonOS。在「更多」中确认「本机已连接」，点击「保存」。

剪藏保存在本机，离线可用。自动保存默认关闭。跨设备同步需另行安装支持剪藏同步的 PersonOS Node，本页下载不含 Node。

手动安装的扩展不会通过商店自动更新。切换到商店版前请移除手动加载的副本。移除会清空扩展设置和日志，已入库的剪藏仍保留在 Mac 上。

</details>

<details>
<summary><strong>Release verification · 校验与构建信息</strong></summary>

Run each command in the folder containing the download and its matching checksum.

{{checksums}}

Build {{build}} supports Chrome extension {{chrome_version}}. The Mac bundle contains {{bundled_chrome}} resources for development. GitHub’s source archives cover [the base commit]({{revision_url}}). The signed build includes additional connector and sync changes and cannot be reproduced from those archives alone.

GitHub 自动生成的源码包只对应基础提交。签名版还包含连接器和同步改动，单靠该源码包无法复现。

</details>

[Compare source tags]({{compare_url}}) · [Extension privacy policy](https://github.com/2049lab/personos-hub/blob/main/docs/browser-privacy.md) · [Report an issue](https://github.com/2049lab/PersonOS/issues)
