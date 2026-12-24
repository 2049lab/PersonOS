# iCloud 同步

Mac 和 iPhone 共用一个入口，默认关闭。只保存你主动加入的文字副本和直接新建的资料。原件、附件、登录凭据、审批记录不会自动加入。两个模式分开存放，不自动互相复制。本机 AI 和 [PersonOS 云](../Cloud/README.md) 均无此空间的读取接口。

| 方式 | 可用条件 | 资料格式 | 修改时 |
| --- | --- | --- | --- |
| iCloud 云盘文件夹 | 在两端选同一个私人文件夹 | 明文 JSON 文件 | 另存副本，原版本保留 |
| iCloud 私有数据库 | 两端具备同一容器的 CloudKit 签名 | CloudKit 加密字段 | 更新同一份，遇到冲突则人工处理 |

正文中的标签一并保存。在文本末尾输入 `#` 或 `#读书/` 可补全本空间的已有标签，搜索 `#读书` 也能找到 `#读书/小说`。在[跨空间标签浏览](../docs/tag-directory.md)中可与同标签的本机资料对照。

## iCloud 云盘文件夹

1. 在访达的 iCloud 云盘中新建一个私人文件夹。建议使用单独目录，不要共享给别人。
2. 在 Mac 打开「iCloud 同步」，点击「选择文件夹」。在 iPhone 的「设备 → iCloud」中选择云盘里的同一个目录。两台设备需登录同一个 Apple 账号并开启 iCloud 云盘。
3. 新建或主动加入一条资料，点击「加入」。当前版本会生成一个 `PersonOS-<UUID>.json` 文件。标题、来源、时间和正文都是明文，能访问目录的人和应用都可阅读。
4. 在另一台设备打开这个空间，点刷新，或在解锁后等待约 30 秒自动刷新。同步进度由系统的云盘服务决定。界面会显示文件夹名和上次读取时间，仅代表本机读取状态。选择普通本机目录不会上传到 iCloud。
5. 修改后选择「另存副本」。原版本保持不变。删除前会重新读取并核对文件内容，内容已变更时拒绝删除。删除会同步到使用同一目录的其他设备。选择「断开文件夹」只移除当前设备保存的书签，不删除目录或文件。

客户端只列出所选目录第一层符合命名和格式的副本，跳过符号链接。访问时使用系统提供的目录授权与书签，并通过 NSFileCoordinator 协调读写。系统撤销授权后需要重新选择。详见 [Apple 的目录授权说明](https://developer.apple.com/documentation/uikit/providing-access-to-directories)及[文件协调接口](https://developer.apple.com/documentation/foundation/nsfilecoordinator)。

## 私有数据库的签名配置

两端主应用需要在同一开发者团队下关联容器 `iCloud.com.galapand.personos.context`，开启 iCloud 中的 CloudKit，为各自的 App ID 重新生成对应环境的签名配置。两端需使用同一 Development 或 Production 环境。参阅 [Apple 的 iCloud 配置说明](https://developer.apple.com/documentation/xcode/configuring-icloud-services)。

| 设置 | 取值 |
| --- | --- |
| Mac 主应用 | `com.personos.local` |
| iOS 主应用 | `com.galapand.personos.context` |
| `com.apple.developer.icloud-container-identifiers` | 数组，包含 `iCloud.com.galapand.personos.context` |
| `com.apple.developer.icloud-services` | 数组，包含 `CloudKit` |
| `com.apple.developer.icloud-container-environment` | 开发验证用 `Development` |

Mac 读取进程的实际签名权限。iPhone 开发环境使用 [CloudKit 配置](../iPhone/project.yml) 与[对应权限文件](../iPhone/App/CloudKit.entitlements)，仅在签名带有对应容器权限时启用编译条件 `PERSONOS_ICLOUD`。未配置的常规构建、模拟器与设置了 `PERSONOS_HOME` 的隔离环境均不会初始化容器。

使用私有数据库内的自定义区域 `PersonSpaceV1` 和记录类型 `PersonTextV1`，字段 `payload` 必须为通过 `encryptedValues` 写入的加密字节。开发环境首次写入生成字段后，生产发布前在 CloudKit Console 核对并部署 schema。该字段不建索引，标题、全文和标签匹配在设备内完成。详见 [Apple 的加密字段说明](https://developer.apple.com/documentation/cloudkit/encrypting-user-data)。

## 私有数据库的读写与冲突

- 每次解锁先核验 iCloud 身份，确认账号后才读取该账号的本机缓存。缓存和待提交改动以 AES-GCM 一并封装，密钥存本机钥匙串。账号切换时停止发送、清空内存并暂停原账号同步。新账号需要重新开启。
- 开启后可主动同步，也会在工作区可用时约每分钟检查一次。通过[区域增量读取](https://developer.apple.com/documentation/cloudkit/ckdatabase/recordzonechanges%28inzonewith%3Asince%3Adesiredkeys%3Aresultslimit%3A%29)拉取分页变更。令牌失效会重读该区域，保留待提交改动。服务要求延迟重试时遵循其等待时间。
- 正文上限 400,000 字节。保存先写本机加密队列，「待同步」列表可逐条查看新增、修改和删除，也可确认撤回仍在等待的本机改动。撤回前会核对修订。若 iCloud 已收到之前的改动，下次同步仍可读到。已解锁且确认账号后断网仍可编辑。冷启动离线时要等账号核验后再读取。暂停同步会保留缓存及待提交改动，同一账号下次开启时继续。
- 写入使用独立的修订标识，加上 CloudKit 的[记录版本检查](https://developer.apple.com/documentation/cloudkit/ckmodifyrecordsoperation/recordsavepolicy/ifserverrecordunchanged)。冲突会显示两个版本。选择单一版本时再次确认。两边都保有文字时也能保留两份。删除以不含正文、标题与来源的空修订覆盖当前内容，仅保留随机记录和版本标识，以防离线编辑直接覆盖另一个设备的删除。
- iCloud 不参与 AI 申请中转。它不会为 PersonOS 云或配对的 Mac 授予额外访问权限。这里不承诺云端历史备份已擦除。

## 验证

运行 `AppleSync/Tests/run.sh`。文件夹测试在临时目录内验证两个实例的读写、书签恢复、另存副本、拒绝删除已变更文件、过滤符号链接、刷新、断开和跨重启读取。私有数据库测试覆盖未配置构建、标签层级、密封缓存、密钥错误、损坏文件、离线队列重载、待上传改动撤回、重复回执、两端并发修改、删除冲突与三种处理策略。

测试只用临时目录、临时密钥和虚构内容。未连接真实云盘，未验证两端的 iCloud 服务到达时间。CloudKit 实际验收还需要具备上述签名权限的 Mac 和 iPhone，在同一环境中验证写入、跨端增量、断网恢复、账号切换和删除。
