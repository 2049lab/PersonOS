# 跨网络连接

默认只在局域网配对。已有可互通的 VPN 时，直接在 iPhone「设备 → 专网直连」填写 Mac 的专网 IPv4 地址。两端都不需要云账号或公网入站端口。

需要通过互联网访问，或需要系统通知时，可以部署这个独立中继。它连接已经配过对的 iPhone 和 Mac。Mac 上的 PersonOS 须在线。配对后，应用锁定时只允许同步手记文字，浏览其他资料或审批仍需解锁。Mac 休眠时连接暂停。[PersonOS 云](../Cloud/README.md)是另一个独立空间，手机访问主动上传的文字时可以不依赖 Mac。

## 连接两端

1. 在同一局域网，用 iPhone 扫描 Mac「使用与授权 → AI 与设备」中的配对码。
2. 在 Mac「跨网络连接 → 设置中继」输入中继的 HTTPS 根地址和一次性接入码，验证指纹。接入码十分钟内有效，只能使用一次。
3. 在同一局域网打开一次手机端，在「设备」核对中继域名。手机从已配对的 Mac 取得连接信息。手机先尝试局域网，再尝试专网，最后才用中继。直连失败后八秒内复用失败状态，避免每次操作都等待。发送后连接中断时，请先查阅审计记录核对结果。
4. 如需锁屏提醒，在手机「设备 → 跨网络与通知」开启「审批通知」，允许系统通知。两端均可查看注册状态。长按通知可在系统解锁后拒绝，或进入 App 核对申请。放行资料仍需主动勾选和生物识别。提醒过期时以当前授权页为准。

关闭中继会保留局域网配对。解除配对会同时停止所有连接。若手机离线移除了配对，还需在 Mac 上撤销。仅换网不需要重新配对。

## 部署

使用专门的服务域名和 HTTPS 反向代理。以下命令在服务器的 `Relay/` 目录执行。Compose 只映射宿主机回环端口，不要把 8787 直接暴露到公网。

```sh
docker compose up -d --build --wait
curl --fail http://127.0.0.1:8787/livez
docker compose exec -T relay python -m Relay.store invite
```

在宿主机的 Caddy 服务环境中设置 `PERSONOS_RELAY_DOMAIN`，把 [Caddyfile](Caddyfile) 中的站点并入现有配置。使用其他代理时，保留 Authorization 请求头，禁用请求与响应缓存，禁止记录令牌、通道路径和消息体，设置至少 30 秒上游超时、16 MB 请求上限，按 IP 限制并发与请求频率。开发时可设置 `PERSONOS_RELAY_PORT` 改变宿主机回环端口。正式 iPhone 端只接受根路径 HTTPS 地址。仅 Mac 和模拟器可用回环 HTTP 测试。

如果服务器已经缓存了相同系列的 Python 基础镜像，也可以先执行 `docker compose build --build-arg PYTHON_IMAGE=python:3.12.14-slim-bookworm`，再用 `docker compose up -d --no-build --wait`。

服务使用单机 SQLite WAL 和独立持久卷，适用于个人部署。镜像以 UID 10001 运行。数据卷应限制访问并启用磁盘加密。多个独立实例不共享邮箱，请勿在不同主机的独立卷之间轮询分流。生产环境另需监控磁盘、拒绝率、延迟和失效推送。没有部署到公共 PersonOS 服务。

## 可选的 Apple 推送

在 Apple 开发者账号中为应用启用 Push Notifications，并在服务器单独配置 APNs 签名密钥。私钥在仓库外保管，只有服务用户可读。Compose 本机的文件挂载要让容器内 UID 10001 能读到该文件。使用密钥管理工具向启动命令注入以下变量，不要把密钥内容写入镜像或客户端。

| 变量 | 用途 |
| --- | --- |
| `APNS_KEY_PATH` | 宿主机上 .p8 的绝对路径 |
| `APNS_TEAM_ID`、`APNS_KEY_ID` | 开发团队与推送密钥标识 |
| `APNS_TOPIC` | 默认 `com.galapand.personos.context`，应和手机签名包匹配 |
| `APNS_SANDBOX` | 开发签名用 1，生产签名用 0。两种环境分别部署 |

```sh
docker compose -f compose.yaml -f push.yaml up -d --build --wait
docker compose -f compose.yaml -f push.yaml exec -T relay python -m Relay.store invite
```

无需 APNs 的部署只用第一个 Compose 文件。切换环境时需更新手机签名与设备注册。服务通过 HTTP/2 向 Apple 发送通用提醒，有效期不超过申请期限。Apple 接受请求后，设备仍可能因系统策略或网络状况延迟收到。可参阅 Apple 的[令牌授权](https://developer.apple.com/documentation/usernotifications/establishing-a-token-based-connection-to-apns)和[通知请求](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns)。

## 信息边界

- 局域网用配对时生成的 TLS 预共享密钥。中继链路通过 CryptoKit 为请求、响应和连接身份分别派生密钥。AES-GCM 认证通道、会话、消息标识和方向。解锁后重新建立会话，重复、过期和旧会话的请求无法再次执行。
- 中继看到 IP、连接时间、通道标识、密文长度和路由信息。启用通知时还会保存设备推送令牌，接收申请 UUID 和到期时间。通知不含搜索词、来源、应用名、摘录或审批决定。即使收到合法通知，也必须连回已配对的 Mac 核对申请。
- 每个通道最多 8 条在途请求，邮箱过期时间 21 秒。完成请求、在线撤销或切换会话会移除对应消息。推送去重标识到期后清理，闲置通道 30 天后清理。删除为数据库逻辑删除，卷快照与备份需另行管理。网络中断可能使中继收不到撤销命令，本机停止服务立即生效。
- 仅把接入码交给自己的 Mac。APNs 令牌仅由已配对手机注册，关闭通知或 Apple 报告标识失效后移除。切换中继需重新选择是否开启通知。

## 隔离测试

在项目根目录，用 Python 3.11 以上执行。测试只使用临时目录、虚构资料和回环端口，不向 Apple 发出请求。

```sh
python3 -m venv Relay/.venv
Relay/.venv/bin/python -m pip install -r Relay/requirements.txt
Relay/.venv/bin/python -B -m unittest -v Relay.Tests.test_relay
Relay/.venv/bin/python -B -m Relay.Tests.launch iPhone/test-link.sh "$SIMULATOR_UDID" --full
```

还可以把最后一行的 `iPhone/test-link.sh "$SIMULATOR_UDID" --full` 换成 `Tests/run.sh --trust`，检查手机在中继上结束限时授权，以及 Mac 锁定、恢复和重新验证。

最后一项需要空白 iOS 模拟器与 Mac 开发环境。模拟器先在本机网络配对，再使用不可达的直连端口，强制从中继完成写入、申请、选择、审计、通知拒绝及解除配对。测试服务使用临时签名密钥，把实际生成的通知体送进本地收件箱。服务退出前检查通道与队列已清空。真实跨运营商网络、推送送达、锁屏和 Face ID 请按 [iPhone 验收说明](../iPhone/README.md)另外验证。
