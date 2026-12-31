---
title: 测试与贡献
description: "第一次贡献可以从一条虚构记录开始。先复现问题，写下预期行为，再用相同输入验证修改。PersonOS 接受中文或英文的 Issue 和拉取请求。"
---

第一次贡献可以从一条虚构记录开始。先复现问题，写下预期行为，再用相同输入验证修改。PersonOS 接受中文或英文的 Issue 和拉取请求。

## 选择仓库

| 改动 | 提交位置 |
| --- | --- |
| Mac、iPhone、授权、同步、检索适配器和集成测试 | [PersonOS](https://github.com/2049lab/PersonOS/blob/main/CONTRIBUTING.md) |
| 官方采集器、解析器与打包工具 | [PersonOS Hub](https://github.com/2049lab/personos-hub/blob/main/CONTRIBUTING.md) |
| 社区采集器 | 采集器详情中列出的发布者仓库。新项目可从[示例采集器](../collector/)起步 |
| 记忆和检索算法 | [TiMem](https://github.com/2049lab/timem#development) |

涉及新增权限、扩大读取范围、迁移记录 ID 或引入新运行环境时，先在 Hub [讨论接口变更](https://github.com/2049lab/personos-hub/issues/new?template=design.yml)。如果客户端行为也会变化，请更新[宿主协议](https://github.com/2049lab/PersonOS/blob/main/docs/connector-protocol.md)，并在两边的拉取请求中相互引用。

## 运行跨平台检查

在 Linux 或 macOS 上准备 Git、Python 3.11 及以上版本和 Node.js 22 及以上版本。用 Git 克隆 PersonOS，在仓库根目录运行以下命令。无需安装应用、登录账号或准备签名证书。

```sh
python3.11 -IB Tests/checks.py
Tests/retrieval.sh
```

- [源码检查](https://github.com/2049lab/PersonOS/blob/main/Tests/checks.py)会在首次运行时补齐缺失的 Hub 子模块，检查已跟踪的文件、设计变量和本地化资源，再运行连接器、浏览器和记忆测试。部分测试会使用本机回环连接。
- [检索测试](https://github.com/2049lab/PersonOS/blob/main/Tests/retrieval.sh)首次在 `.build/retrieval-tests` 安装固定依赖，用临时资料库检查来源限制、排序、引用位置和撤回。

两条命令都应以状态码 0 退出。[持续集成](https://github.com/2049lab/PersonOS/blob/main/.github/workflows/checks.yml)还会在 Linux 上逐个解析 Swift 源文件。

## 验证 Mac 改动

按[源码构建](../build/)准备 Mac 工具，再根据改动选择测试。

| 验证对象 | 在仓库根目录运行 |
| --- | --- |
| 应用与资料库 | `bash Tests/run.sh` |
| 锁定与解锁 | `bash Tests/run.sh --lock` |
| 读取审批、拒绝和取消 | `bash Tests/run.sh --access` |
| 本机同步与冲突处理 | `bash AppleSync/Tests/run.sh` |

## 提交前核对

运行 `git diff --cached` 检查准备提交的内容。拉取请求写清用户会看到的变化、复现步骤、测试结果和未验证的设备。涉及存储或同步时，说明哪些数据会离开设备，已有记录会怎样处理。

示例和截图只用虚构资料。怀疑存在越权读取或数据泄露时，请按[安全报告指引](https://github.com/2049lab/PersonOS/blob/main/SECURITY.md)私下反馈，避免公开日志、凭据或配对码。
