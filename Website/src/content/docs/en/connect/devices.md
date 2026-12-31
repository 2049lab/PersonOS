---
title: Connect another Mac
description: "Choose the Mac that holds your library as your personal host. A second Mac can search that library, send selected AI sessions to it, or do both. You grant each permission separately."
---

Choose the Mac that holds your library as your personal host. A second Mac can search that library, send selected AI sessions to it, or do both. You grant each permission separately.

## Pair the two Macs

Install [PersonOS Preview 4](https://github.com/2049lab/PersonOS/releases/tag/v0.2.0-preview.4) on both Macs and put them on the same local or private network. Unlock PersonOS on each and open **授权 → AI 与设备 → 个人主机** (Access → AI and devices → Personal host). In builds from the current source, start in Settings instead.

1. **On the host**, choose **使用这台 Mac 托管** (Host on this Mac). Review **Mac 接入范围** (Network access), click **开启托管** (Start hosting), and authenticate. Note the host address shown.
2. **On the second Mac**, choose **连接已有主机** (Connect to a host). Enter the host’s local `.local` name or private IPv4 address. If you use Tailscale, you can click **查找专网设备** to find it. Click **生成配对请求** (Generate pairing request), then **复制配对请求** (Copy request).
3. **On the host**, paste the request under **添加 Mac** within two minutes. Check the device name, select the permissions you need, and click **允许接入** (Allow access). Share the request only with your own host. Generate a new one if it expires.

## Check the connection

- **浏览与搜索资料** (Browse and search) — On the second Mac, open **个人主机** in the sidebar, select **手记** (Notes), and search for a note you know is on the host. Choose **本机资料** to return. You fetch visible excerpts on demand without copying the library.
- **同步 AI 会话** (Sync AI sessions) — On the second Mac, choose sources and click **应用并完成** (Apply and finish). Check that a test conversation arrives on the host. This sends existing and new sessions from those sources. Original logs stay on the second Mac. In Preview 4 this permission excludes browser clips and photos.

## If the host is unavailable

If you see **等待主机** (Waiting for host), wake the host Mac, check the network, and make sure PersonOS is running and unlocked. Hosting pauses by default when the screen locks. **桌面锁定后继续提供服务** keeps hosting active during screen lock. Manually locking PersonOS, quitting it, or putting the host to sleep still pauses hosting.

To revoke access, find the Mac under **已配对的设备** (Paired devices) on the host and click **移除** (Remove). Sessions already received stay on the host.
