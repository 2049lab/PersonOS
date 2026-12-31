import Foundation

/// These are the host's own messages from Mac/Kristal/hub.py, including cached
/// source errors. Unknown messages and third-party metadata must pass through.
enum HubCatalogLabels {
    static func message(_ original: String) -> String {
        switch original {
        case "其他源不能覆盖默认市场的同名插件。": String(localized: "其他源不能覆盖默认市场的同名插件。")
        case "压缩包有多余或缺少的文件，请用 Hub 打包工具重新生成。": String(localized: "压缩包有多余或缺少的文件，请用 Hub 打包工具重新生成。")
        case "发布者信息不完整，请刷新市场后重试。": String(localized: "发布者信息不完整，请刷新市场后重试。")
        case "发布者或代码仓库已变更。请先卸载，再确认新的来源。": String(localized: "发布者或代码仓库已变更。请先卸载，再确认新的来源。")
        case "同名插件已由其他来源安装。请先卸载旧插件。": String(localized: "同名插件已由其他来源安装。请先卸载旧插件。")
        case "客户端不支持此执行入口。": String(localized: "客户端不支持此执行入口。")
        case "客户端包含较新的版本。": String(localized: "客户端包含较新的版本。")
        case "已安装当前或较新版本。": String(localized: "已安装当前或较新版本。")
        case "已添加此源。": String(localized: "已添加此源。")
        case "插件内容已更改，请重新确认。": String(localized: "插件内容已更改，请重新确认。")
        case "插件未安装。": String(localized: "插件未安装。")
        case "文件夹中需要包含 connector.json。": String(localized: "文件夹中需要包含 connector.json。")
        case "文件校验失败，请重新获取插件。": String(localized: "文件校验失败，请重新获取插件。")
        case "无法覆盖内置插件。": String(localized: "无法覆盖内置插件。")
        case "无法读取仓库。请检查网络、仓库地址及系统 Git 登录权限，也可本地安装 ZIP。": String(localized: "无法读取仓库。请检查网络、仓库地址及系统 Git 登录权限，也可本地安装 ZIP。")
        case "无法读取插件，请检查格式、文件权限和完整性。": String(localized: "无法读取插件，请检查格式、文件权限和完整性。")
        case "旧版安装缺少发布者信息。请卸载后重新安装以确认来源。": String(localized: "旧版安装缺少发布者信息。请卸载后重新安装以确认来源。")
        case "此包不提供采集功能。": String(localized: "此包不提供采集功能。")
        case "此目录缺少有效的 index.json。": String(localized: "此目录缺少有效的 index.json。")
        case "源数量已达上限。": String(localized: "源数量已达上限。")
        case "源目录无效或不兼容，请检查 index.json 和采集器格式。": String(localized: "源目录无效或不兼容，请检查 index.json 和采集器格式。")
        case "请在 iPhone 上配置。": String(localized: "请在 iPhone 上配置。")
        case "请粘贴 HTTPS Git 仓库地址，不要附带账号、密码或参数。": String(localized: "请粘贴 HTTPS Git 仓库地址，不要附带账号、密码或参数。")
        case "请选择 connector.json、插件目录或 16 MiB 以内的单插件 ZIP。": String(localized: "请选择 connector.json、插件目录或 16 MiB 以内的单插件 ZIP。")
        case "请选择包含 index.json 的目录。": String(localized: "请选择包含 index.json 的目录。")
        case "请选择本机文件，不支持符号链接。": String(localized: "请选择本机文件，不支持符号链接。")
        case "随客户端提供。": String(localized: "随客户端提供。")
        case "需要客户端原生支持。": String(localized: "需要客户端原生支持。")
        case "默认市场已不再收录此插件。已安装的副本可在这里卸载。": String(localized: "默认市场已不再收录此插件。已安装的副本可在这里卸载。")
        default: original
        }
    }

    /// A scope can change independently of a package's version. Only show
    /// the translation for the exact pair of fields shipped in Hub/index.json.
    /// Examples are catalog content, and are always displayed verbatim.
    static func scope(_ original: HubDisclosure?, for id: String) -> HubDisclosure? {
        guard let original else { return nil }
        let reads: String
        let saves: String
        switch (id, original.reads, original.saves) {
        case ("agent-sessions", "定期读取所选智能体的本机会话，也可手动导入对话文件", "会话标题、双方发言正文、角色和时间"):
            reads = String(localized: "定期读取所选智能体的本机会话，也可手动导入对话文件")
            saves = String(localized: "会话标题、双方发言正文、角色和时间")
        case ("airtable", "所选表中所有成员近 7 天新建的记录，取最新 100 条", "创建时间和按名称排序的前 20 个文本、数字或开关字段，每个值最多 1000 字符"):
            reads = String(localized: "所选表中所有成员近 7 天新建的记录，取最新 100 条")
            saves = String(localized: "创建时间和按名称排序的前 20 个文本、数字或开关字段，每个值最多 1000 字符")
        case ("amazingmarvin", "当天计划里的任务和项目", "名称、任务或项目类型、计划日期、截止日期和完成状态"):
            reads = String(localized: "当天计划里的任务和项目")
            saves = String(localized: "名称、任务或项目类型、计划日期、截止日期和完成状态")
        case ("anki", "所选牌组近 7 天复习过的卡片，取最近修改的 100 张", "最近 200 次复习的时间、评分、牌组和卡片各字段的纯文本正文"):
            reads = String(localized: "所选牌组近 7 天复习过的卡片，取最近修改的 100 张")
            saves = String(localized: "最近 200 次复习的时间、评分、牌组和卡片各字段的纯文本正文")
        case ("app-activity", "从开启时起统计这台电脑的前台应用，连续空闲 5 分钟后暂停", "日期、应用名称、应用标识和每天累计的前台时长"):
            reads = String(localized: "从开启时起统计这台电脑的前台应用，连续空闲 5 分钟后暂停")
            saves = String(localized: "日期、应用名称、应用标识和每天累计的前台时长")
        case ("apple-health", "手机健康中你授权的类型，首次同步历史数据，之后按类型接收变化", "测量值、单位、起止时间、来源和设备，按授权包含个人资料、运动路线及心电图采样"):
            reads = String(localized: "手机健康中你授权的类型，首次同步历史数据，之后按类型接收变化")
            saves = String(localized: "测量值、单位、起止时间、来源和设备，按授权包含个人资料、运动路线及心电图采样")
        case ("apple-notes", "所选文件夹内最近修改的 50 篇未锁定的私人备忘录", "标题、修改时间和纯文本正文，每篇正文最多 32 千字节"):
            reads = String(localized: "所选文件夹内最近修改的 50 篇未锁定的私人备忘录")
            saves = String(localized: "标题、修改时间和纯文本正文，每篇正文最多 32 千字节")
        case ("apple-contacts", "所选来源、分组或单独选中的联系人", "姓名和组织，可分别选择电话和邮箱"):
            reads = String(localized: "所选来源、分组或单独选中的联系人")
            saves = String(localized: "姓名和组织，可分别选择电话和邮箱")
        case ("apple-mail", "所选邮箱中最近 7 天的邮件和后续新邮件", "主题、收件时间、可用时的原邮件链接，可选发件人"):
            reads = String(localized: "所选邮箱中最近 7 天的邮件和后续新邮件")
            saves = String(localized: "主题、收件时间、可用时的原邮件链接，可选发件人")
        case ("apple-planner", "所选日历和提醒清单中过去 7 天、今天及未来 14 天的项目，每类取距现在最近的 500 项", "标题、日程起止时间和全天标记，提醒的状态及到期或完成时间"):
            reads = String(localized: "所选日历和提醒清单中过去 7 天、今天及未来 14 天的项目，每类取距现在最近的 500 项")
            saves = String(localized: "标题、日程起止时间和全天标记，提醒的状态及到期或完成时间")
        case ("asana", "各工作区中分配给我的未完成任务，合计最多 100 项", "任务名、到期日、修改时间、任务链接和最多 4096 字符的备注正文"):
            reads = String(localized: "各工作区中分配给我的未完成任务，合计最多 100 项")
            saves = String(localized: "任务名、到期日、修改时间、任务链接和最多 4096 字符的备注正文")
        case ("attio", "指定工作区成员名下最近创建的 100 项任务", "指定成员的任务正文、完成状态、创建时间和截止时间"):
            reads = String(localized: "指定工作区成员名下最近创建的 100 项任务")
            saves = String(localized: "指定成员的任务正文、完成状态、创建时间和截止时间")
        case ("audiobookshelf", "当前账号近 30 天开始的有声书和播客播放记录，按更新时间最多查 150 条", "书名、节目或单集名、媒体类型、开始时间和实际收听时长"):
            reads = String(localized: "当前账号近 30 天开始的有声书和播客播放记录，按更新时间最多查 150 条")
            saves = String(localized: "书名、节目或单集名、媒体类型、开始时间和实际收听时长")
        case ("bangumi", "当前账号收藏列表前 50 项里的公开作品", "作品名、类型、收藏状态、个人评分、集数和卷数进度、更新时间及链接"):
            reads = String(localized: "当前账号收藏列表前 50 项里的公开作品")
            saves = String(localized: "作品名、类型、收藏状态、个人评分、集数和卷数进度、更新时间及链接")
        case ("bear", "按指定标签精确匹配本机笔记，从前 30 条结果中读取未锁定的私人笔记", "标题、修改时间和笔记正文，每篇正文最多 32 千字节"):
            reads = String(localized: "按指定标签精确匹配本机笔记，从前 30 条结果中读取未锁定的私人笔记")
            saves = String(localized: "标题、修改时间和笔记正文，每篇正文最多 32 千字节")
        case ("beeminder", "当前账号近 7 天有更新的个人目标测量记录", "目标名、测量值、单位、测量时间和归属日期"):
            reads = String(localized: "当前账号近 7 天有更新的个人目标测量记录")
            saves = String(localized: "目标名、测量值、单位、测量时间和归属日期")
        case ("bitbucket", "指定仓库中我发起的合并请求，按更新时间取最近 50 条", "仓库名、请求编号、标题、状态和更新时间"):
            reads = String(localized: "指定仓库中我发起的合并请求，按更新时间取最近 50 条")
            saves = String(localized: "仓库名、请求编号、标题、状态和更新时间")
        case ("box-live", "当前账号最近访问列表中每个文件的最后一次操作，最多 100 项", "文件名、操作类型和时间，评论仅记操作类型"):
            reads = String(localized: "当前账号最近访问列表中每个文件的最后一次操作，最多 100 项")
            saves = String(localized: "文件名、操作类型和时间，评论仅记操作类型")
        case ("browser", "手动剪藏的网页、选文、截图和对话。可单独开启自动保存对话和新增书签。", "网页内容、原文链接、批注、标签、对话及新增书签的标题和网址"):
            reads = String(localized: "手动剪藏的网页、选文、截图和对话。可单独开启自动保存对话和新增书签。")
            saves = String(localized: "网页内容、原文链接、批注、标签、对话及新增书签的标题和网址")
        case ("calcom", "过去 7 天至未来 7 天内由我主持的预约，从首批 100 项中筛选", "预约标题、起止时间和状态"):
            reads = String(localized: "过去 7 天至未来 7 天内由我主持的预约，从首批 100 项中筛选")
            saves = String(localized: "预约标题、起止时间和状态")
        case ("calendar-exports", "所选文件夹中日历导出文件里的每个日程", "标题、起止时间、地点、说明正文和重复规则"):
            reads = String(localized: "所选文件夹中日历导出文件里的每个日程")
            saves = String(localized: "标题、起止时间、地点、说明正文和重复规则")
        case ("calendly", "过去 7 天至未来 7 天内我参与的预约，按开始时间从晚到早取 100 项", "预约名称、起止时间和状态"):
            reads = String(localized: "过去 7 天至未来 7 天内我参与的预约，按开始时间从晚到早取 100 项")
            saves = String(localized: "预约名称、起止时间和状态")
        case ("calibre", "所选本地书库里最近入库、阅读或标注的 200 本书", "书名、作者、标签、入库时间、桌面阅读进度、划线和书签数量及最近标注时间"):
            reads = String(localized: "所选本地书库里最近入库、阅读或标注的 200 本书")
            saves = String(localized: "书名、作者、标签、入库时间、桌面阅读进度、划线和书签数量及最近标注时间")
        case ("capsulecrm", "逐页读取当前工作区可见的待办，按负责人筛出分配给我的任务", "我的任务编号、描述、状态、截止日期和更新时间"):
            reads = String(localized: "逐页读取当前工作区可见的待办，按负责人筛出分配给我的任务")
            saves = String(localized: "我的任务编号、描述、状态、截止日期和更新时间")
        case ("chatgpt", "所选对话导出文件里每个会话当前分支的可见问答", "会话标题、发言角色、时间、消息正文和语音转写文本"):
            reads = String(localized: "所选对话导出文件里每个会话当前分支的可见问答")
            saves = String(localized: "会话标题、发言角色、时间、消息正文和语音转写文本")
        case ("chrome", "所选浏览器书签导出文件中带有添加时间的网页书签", "书签标题、添加时间和去掉查询参数与片段的网页地址"):
            reads = String(localized: "所选浏览器书签导出文件中带有添加时间的网页书签")
            saves = String(localized: "书签标题、添加时间和去掉查询参数与片段的网页地址")
        case ("claude", "所选对话导出文件中各会话里可见的用户和助手消息", "会话标题、角色、消息正文和发送时间"):
            reads = String(localized: "所选对话导出文件中各会话里可见的用户和助手消息")
            saves = String(localized: "会话标题、角色、消息正文和发送时间")
        case ("clickup", "各工作区中分配给我的未关闭任务，按更新时间查询，合计最多 100 项", "任务名、状态、更新时间、链接和最多 4096 字符的描述正文"):
            reads = String(localized: "各工作区中分配给我的未关闭任务，按更新时间查询，合计最多 100 项")
            saves = String(localized: "任务名、状态、更新时间、链接和最多 4096 字符的描述正文")
        case ("clockify", "当前工作区中我近 7 天内开始并结束的计时记录，最多 200 条", "工作描述、起止时间和计时秒数"):
            reads = String(localized: "当前工作区中我近 7 天内开始并结束的计时记录，最多 200 条")
            saves = String(localized: "工作描述、起止时间和计时秒数")
        case ("confluence", "我创建的页面中最近修改的 25 页，限定当前版本及活跃空间", "页面标题、最近修改时间及可用的搜索摘要，最多 2000 字符"):
            reads = String(localized: "我创建的页面中最近修改的 25 页，限定当前版本及活跃空间")
            saves = String(localized: "页面标题、最近修改时间及可用的搜索摘要，最多 2000 字符")
        case ("contact-exports", "所选文件夹中通讯录导出文件里的每张联系人名片", "姓名、机构、电话号码、邮箱和邮寄地址"):
            reads = String(localized: "所选文件夹中通讯录导出文件里的每张联系人名片")
            saves = String(localized: "姓名、机构、电话号码、邮箱和邮寄地址")
        case ("copilot", "所选命令行或编辑器会话目录中最近修改的 128 个会话文件，最多取 512 轮问答", "提问正文、助手回复正文和对话时间"):
            reads = String(localized: "所选命令行或编辑器会话目录中最近修改的 128 个会话文件，最多取 512 轮问答")
            saves = String(localized: "提问正文、助手回复正文和对话时间")
        case ("cursor", "从启用编辑器对话钩子起，读取本地队列中最近完成的 512 轮问答", "用户问题正文、助手回复正文和收到回复的时间"):
            reads = String(localized: "从启用编辑器对话钩子起，读取本地队列中最近完成的 512 轮问答")
            saves = String(localized: "用户问题正文、助手回复正文和收到回复的时间")
        case ("dart", "分配给我的任务，按更新时间取最近 100 项", "任务标题、所属看板、状态和更新时间"):
            reads = String(localized: "分配给我的任务，按更新时间取最近 100 项")
            saves = String(localized: "任务标题、所属看板、状态和更新时间")
        case ("devto", "当前账号已发布文章列表中的前 30 篇", "文章标题、发布时间、标签和最多 1024 字符的文章简介"):
            reads = String(localized: "当前账号已发布文章列表中的前 30 篇")
            saves = String(localized: "文章标题、发布时间、标签和最多 1024 字符的文章简介")
        case ("dida", "收集箱及最多 20 个清单中的个人待办、我负责的共享任务和近 7 天已完成的任务", "标题、状态、开始和截止时间。未完成记录即使无变化也会移到最新采集日零点，完成后按实际完成时间另存"):
            reads = String(localized: "收集箱及最多 20 个清单中的个人待办、我负责的共享任务和近 7 天已完成的任务")
            saves = String(localized: "标题、状态、开始和截止时间。未完成记录即使无变化也会移到最新采集日零点，完成后按实际完成时间另存")
        case ("dingtalk", "所选账号过去 3 天、今天及未来 7 天内开始的主日历日程和到期的本人待办", "日程标题和起止时间、待办标题、完成状态和截止时间"):
            reads = String(localized: "所选账号过去 3 天、今天及未来 7 天内开始的主日历日程和到期的本人待办")
            saves = String(localized: "日程标题和起止时间、待办标题、完成状态和截止时间")
        case ("discord", "所选频道聊天导出文件中由成员发送的普通文字消息和回复", "频道名、发言者昵称、消息正文和发送时间"):
            reads = String(localized: "所选频道聊天导出文件中由成员发送的普通文字消息和回复")
            saves = String(localized: "频道名、发言者昵称、消息正文和发送时间")
        case ("discord-live", "通过机器人读取指定文字或公告频道最近 100 条消息中的成员发言和回复", "频道名、发言者用户名、消息正文和发送时间"):
            reads = String(localized: "通过机器人读取指定文字或公告频道最近 100 条消息中的成员发言和回复")
            saves = String(localized: "频道名、发言者用户名、消息正文和发送时间")
        case ("dropbox-live", "授权根目录下最近修改的 100 个文件，限当前层级", "文件名、文件标识和服务器修改时间。修改者可能是其他协作者"):
            reads = String(localized: "授权根目录下最近修改的 100 个文件，限当前层级")
            saves = String(localized: "文件名、文件标识和服务器修改时间。修改者可能是其他协作者")
        case ("eventbrite", "当前账号订单列表的第一页及其关联活动", "活动名称或编号、订单状态、下单时间和活动开始时间"):
            reads = String(localized: "当前账号订单列表的第一页及其关联活动")
            saves = String(localized: "活动名称或编号、订单状态、下单时间和活动开始时间")
        case ("exist", "账号所在时区近 7 天的步数、睡眠和心情指标", "日期、每日步数、睡眠分钟数和心情评分，按指标分别记录"):
            reads = String(localized: "账号所在时区近 7 天的步数、睡眠和心情指标")
            saves = String(localized: "日期、每日步数、睡眠分钟数和心情评分，按指标分别记录")
        case ("fathom", "指定录制者近 7 天创建且已结束的会议录制，取首批最多 10 场", "会议标题、录制起止时间和可用的会议摘要"):
            reads = String(localized: "指定录制者近 7 天创建且已结束的会议录制，取首批最多 10 场")
            saves = String(localized: "会议标题、录制起止时间和可用的会议摘要")
        case ("feishu", "主日历过去和未来各 7 天的日程，以及分配给我的待办和已完成任务各前 100 项", "日程标题和起止时间，任务标题、状态、截止时间及创建或完成时间"):
            reads = String(localized: "主日历过去和未来各 7 天的日程，以及分配给我的待办和已完成任务各前 100 项")
            saves = String(localized: "日程标题和起止时间，任务标题、状态、截止时间及创建或完成时间")
        case ("figma", "所选设计文件中所有人的评论和回复，按发布时间取最近 100 条", "发言者昵称、评论或回复正文、发布时间和已解决标记"):
            reads = String(localized: "所选设计文件中所有人的评论和回复，按发布时间取最近 100 条")
            saves = String(localized: "发言者昵称、评论或回复正文、发布时间和已解决标记")
        case ("file-import", "每次选择的邮件、短信、笔记、书签、日历、联系人、转写、健康或表格文件", "按格式保留邮件收发人及正文、短信或笔记正文、书签链接、日程、联系信息、转写文本、每日健康汇总或表格行"):
            reads = String(localized: "每次选择的邮件、短信、笔记、书签、日历、联系人、转写、健康或表格文件")
            saves = String(localized: "按格式保留邮件收发人及正文、短信或笔记正文、书签链接、日程、联系信息、转写文本、每日健康汇总或表格行")
        case ("flomo", "搜索今天和前 6 天创建的笔记，取前 20 条", "创建时间和最多 2048 字符的纯文本正文，前 100 字符用作标题"):
            reads = String(localized: "搜索今天和前 6 天创建的笔记，取前 20 条")
            saves = String(localized: "创建时间和最多 2048 字符的纯文本正文，前 100 字符用作标题")
        case ("gadgetbridge", "从安卓设备自动同步的步数记录，覆盖小米手环 1 至 6 代标准版近 7 天", "按世界时逐日汇总步数、有效采样次数和最后采样时间"):
            reads = String(localized: "从安卓设备自动同步的步数记录，覆盖小米手环 1 至 6 代标准版近 7 天")
            saves = String(localized: "按世界时逐日汇总步数、有效采样次数和最后采样时间")
        case ("git-activity", "所选仓库本地分支中近 30 天匹配作者邮箱的提交，每库最多 100 条", "仓库名、提交标题、提交标识、作者提交时间、改动文件数和增删行数"):
            reads = String(localized: "所选仓库本地分支中近 30 天匹配作者邮箱的提交，每库最多 100 条")
            saves = String(localized: "仓库名、提交标题、提交标识、作者提交时间、改动文件数和增删行数")
        case ("github", "我创建或负责的议题和拉取请求，按更新时间取最近 100 项", "标题、类型、状态、我的角色、链接、更新时间和正文前 4096 字"):
            reads = String(localized: "我创建或负责的议题和拉取请求，按更新时间取最近 100 项")
            saves = String(localized: "标题、类型、状态、我的角色、链接、更新时间和正文前 4096 字")
        case ("githubnotifications", "我参与或被提及的最近 50 个通知线程，含已读和未读", "仓库、主题、类型、通知原因、已读状态和更新时间"):
            reads = String(localized: "我参与或被提及的最近 50 个通知线程，含已读和未读")
            saves = String(localized: "仓库、主题、类型、通知原因、已读状态和更新时间")
        case ("gitlab", "分配给我的议题、我发起的合并请求、指定我评审的合并请求，在所选站点各取最近更新的 100 项", "标题、类型、我的角色、状态、更新时间和合并时间"):
            reads = String(localized: "分配给我的议题、我发起的合并请求、指定我评审的合并请求，在所选站点各取最近更新的 100 项")
            saves = String(localized: "标题、类型、我的角色、状态、更新时间和合并时间")
        case ("gmail", "收件箱近 7 天的邮件和后续新邮件", "主题、收件时间和原邮件链接，可选发件人"):
            reads = String(localized: "收件箱近 7 天的邮件和后续新邮件")
            saves = String(localized: "主题、收件时间和原邮件链接，可选发件人")
        case ("googlecalendar", "主日历中正在进行和未来 14 天的日程，含重复和全天日程", "日程标题、起止时间或全天日期范围"):
            reads = String(localized: "主日历中正在进行和未来 14 天的日程，含重复和全天日程")
            saves = String(localized: "日程标题、起止时间或全天日期范围")
        case ("googlechat", "所选聊天空间最近 50 条消息中的文字消息", "消息正文、发送时间，以及接口提供的发送者显示名（如有）"):
            reads = String(localized: "所选聊天空间最近 50 条消息中的文字消息")
            saves = String(localized: "消息正文、发送时间，以及接口提供的发送者显示名（如有）")
        case ("googleclassroom", "从所选课程最近更新的 50 份作业里筛出已发布的作业", "作业标题、说明正文和更新时间"):
            reads = String(localized: "从所选课程最近更新的 50 份作业里筛出已发布的作业")
            saves = String(localized: "作业标题、说明正文和更新时间")
        case ("googlecontacts", "所选账号通讯录中最近修改的 100 个联系人", "显示名、首选邮箱和电话、修改时间"):
            reads = String(localized: "所选账号通讯录中最近修改的 100 个联系人")
            saves = String(localized: "显示名、首选邮箱和电话、修改时间")
        case ("googledocs", "所选文档首个标签页的正文段落", "文档名、段落正文和修改时间"):
            reads = String(localized: "所选文档首个标签页的正文段落")
            saves = String(localized: "文档名、段落正文和修改时间")
        case ("googledrive", "账号可见的最近修改的 100 个文件，包括他人修改的共享文件", "文件名、文件类型、打开链接和修改时间"):
            reads = String(localized: "账号可见的最近修改的 100 个文件，包括他人修改的共享文件")
            saves = String(localized: "文件名、文件类型、打开链接和修改时间")
        case ("googlemeet", "当前账号可查看的最近 50 场视频会议，无法判断本人是否出席", "会议空间标识和起止时间。会议可见不代表本人出席"):
            reads = String(localized: "当前账号可查看的最近 50 场视频会议，无法判断本人是否出席")
            saves = String(localized: "会议空间标识和起止时间。会议可见不代表本人出席")
        case ("googlesheets", "所选电子表格的指定区域，最多 500 行、30 列", "文件名、区域、按行排列的单元格显示值和文件修改时间"):
            reads = String(localized: "所选电子表格的指定区域，最多 500 行、30 列")
            saves = String(localized: "文件名、区域、按行排列的单元格显示值和文件修改时间")
        case ("googleslides", "所选演示文稿各页文本框和图形内的文字", "文件名、按页排列的文字正文和修改时间"):
            reads = String(localized: "所选演示文稿各页文本框和图形内的文字")
            saves = String(localized: "文件名、按页排列的文字正文和修改时间")
        case ("googletasks", "当前账号前 20 个任务清单中的未完成个人任务，合计最多 100 项", "清单名、任务标题、备注正文、截止日期和更新时间"):
            reads = String(localized: "当前账号前 20 个任务清单中的未完成个人任务，合计最多 100 项")
            saves = String(localized: "清单名、任务标题、备注正文、截止日期和更新时间")
        case ("habitica", "最近完成的 30 项待办中的个人任务", "任务标题和实际完成时间"):
            reads = String(localized: "最近完成的 30 项待办中的个人任务")
            saves = String(localized: "任务标题和实际完成时间")
        case ("habitify", "当前账号当天的习惯打卡日记，按本机日期查询", "习惯名、日期、打卡状态、培养或戒除目标、周期、进度和单位"):
            reads = String(localized: "当前账号当天的习惯打卡日记，按本机日期查询")
            saves = String(localized: "习惯名、日期、打卡状态、培养或戒除目标、周期、进度和单位")
        case ("harvest", "令牌授权的各 Harvest 账号中，本人近 7 个 UTC 自然日已结束的工时记录，每个账号最多 200 条", "项目、任务、工作日期、工时和备注正文，按最后更新时间显示"):
            reads = String(localized: "令牌授权的各 Harvest 账号中，本人近 7 个 UTC 自然日已结束的工时记录，每个账号最多 200 条")
            saves = String(localized: "项目、任务、工作日期、工时和备注正文，按最后更新时间显示")
        case ("hevy", "当前账号最近 10 次训练", "训练开始时间、持续时长、动作数量和总组数"):
            reads = String(localized: "当前账号最近 10 次训练")
            saves = String(localized: "训练开始时间、持续时长、动作数量和总组数")
        case ("home-assistant", "所选的环境或能耗传感器、灯和风扇，最多 8 个，每个取近 24 小时最后 48 次变化", "设备标识、传感器读数或开关状态、变化时间"):
            reads = String(localized: "所选的环境或能耗传感器、灯和风扇，最多 8 个，每个取近 24 小时最后 48 次变化")
            saves = String(localized: "设备标识、传感器读数或开关状态、变化时间")
        case ("huggingface", "我最近更新的 20 个收藏集，含可访问的私有收藏，每个集合最多预览 4 项", "收藏集标题、简介正文、更新时间、条目类型和标识"):
            reads = String(localized: "我最近更新的 20 个收藏集，含可访问的私有收藏，每个集合最多预览 4 项")
            saves = String(localized: "收藏集标题、简介正文、更新时间、条目类型和标识")
        case ("instapaper", "稍后读首页前 150 项中的文章、视频和社交链接", "文章标题、作者、链接、收藏时间和阅读进度"):
            reads = String(localized: "稍后读首页前 150 项中的文章、视频和社交链接")
            saves = String(localized: "文章标题、作者、链接、收藏时间和阅读进度")
        case ("jira", "当前站点分配给我的工单，按更新时间取最近 50 项", "工单编号、标题、状态和更新时间"):
            reads = String(localized: "当前站点分配给我的工单，按更新时间取最近 50 项")
            saves = String(localized: "工单编号、标题、状态和更新时间")
        case ("joplin", "所选私人笔记本中最近修改的 50 篇直属笔记和待办，每篇最多 256 千字节", "标题、正文、修改时间，以及待办的完成状态、截止和完成时间"):
            reads = String(localized: "所选私人笔记本中最近修改的 50 篇直属笔记和待办，每篇最多 256 千字节")
            saves = String(localized: "标题、正文、修改时间，以及待办的完成状态、截止和完成时间")
        case ("karakeep", "云端最近 150 项未归档收藏中的网页链接", "收藏标题、网页链接、手动添加的标签和收藏时间"):
            reads = String(localized: "云端最近 150 项未归档收藏中的网页链接")
            saves = String(localized: "收藏标题、网页链接、手动添加的标签和收藏时间")
        case ("koreader", "本机或同步目录中近 30 天的阅读统计，按当地日期和书籍汇总", "书名、阅读日期、当天首次阅读时间、阅读时长和去重页数"):
            reads = String(localized: "本机或同步目录中近 30 天的阅读统计，按当地日期和书籍汇总")
            saves = String(localized: "书名、阅读日期、当天首次阅读时间、阅读时长和去重页数")
        case ("lichess", "当前账号最近 50 次国际象棋战术练习", "题号、答题时间、对错、题目评分、战术主题和复习链接"):
            reads = String(localized: "当前账号最近 50 次国际象棋战术练习")
            saves = String(localized: "题号、答题时间、对错、题目评分、战术主题和复习链接")
        case ("linear", "分配给我的工单，按更新时间取最近 100 项", "编号、标题、状态、链接、更新时间和说明正文前 4096 字"):
            reads = String(localized: "分配给我的工单，按更新时间取最近 100 项")
            saves = String(localized: "编号、标题、状态、链接、更新时间和说明正文前 4096 字")
        case ("linkding", "所选站点近 30 天内修改的个人书签，收藏和归档各最多 300 条", "书签标题、网站域名、收藏或归档状态、待读标记和修改时间"):
            reads = String(localized: "所选站点近 30 天内修改的个人书签，收藏和归档各最多 300 条")
            saves = String(localized: "书签标题、网站域名、收藏或归档状态、待读标记和修改时间")
        case ("linkhut", "当前账号最近添加的 50 条网页书签", "标题、网页链接、标签、备注正文和收藏时间"):
            reads = String(localized: "当前账号最近添加的 50 条网页书签")
            saves = String(localized: "标题、网页链接、标签、备注正文和收藏时间")
        case ("listenbrainz", "当前账号最近 50 次音乐播放记录", "曲名、艺人、专辑和播放时间"):
            reads = String(localized: "当前账号最近 50 次音乐播放记录")
            saves = String(localized: "曲名、艺人、专辑和播放时间")
        case ("local-folder", "所选文件夹及子目录中新增或修改的文档、图片和源代码，单个文件最多 64 兆字节", "文件名和文件副本，包含文档正文、图片或源代码"):
            reads = String(localized: "所选文件夹及子目录中新增或修改的文档、图片和源代码，单个文件最多 64 兆字节")
            saves = String(localized: "文件名和文件副本，包含文档正文、图片或源代码")
        case ("logseq", "所选本地库页面和日记目录中最近修改的 100 篇笔记，每篇最多 256 千字节", "页面或日记标题、正文、各状态的任务数、日记日期或修改时间"):
            reads = String(localized: "所选本地库页面和日记目录中最近修改的 100 篇笔记，每篇最多 256 千字节")
            saves = String(localized: "页面或日记标题、正文、各状态的任务数、日记日期或修改时间")
        case ("mail-exports", "所选文件夹中的 EML 单封邮件和 MBOX 邮件归档文件", "邮件主题、发件人、收件人、邮件日期和文字正文"):
            reads = String(localized: "所选文件夹中的 EML 单封邮件和 MBOX 邮件归档文件")
            saves = String(localized: "邮件主题、发件人、收件人、邮件日期和文字正文")
        case ("mastodon", "主站账号最近 40 条独立发帖中公开、无敏感标记和内容提示的原创文字帖", "发帖时间和帖子纯文字正文，最多 2048 字"):
            reads = String(localized: "主站账号最近 40 条独立发帖中公开、无敏感标记和内容提示的原创文字帖")
            saves = String(localized: "发帖时间和帖子纯文字正文，最多 2048 字")
        case ("memos", "所选站点近 14 天我更新的个人顶层笔记，含私密、受保护和公开笔记", "首行生成的标题、笔记正文和更新时间"):
            reads = String(localized: "所选站点近 14 天我更新的个人顶层笔记，含私密、受保护和公开笔记")
            saves = String(localized: "首行生成的标题、笔记正文和更新时间")
        case ("microsoft-365", "可选收件箱近 7 天及新增邮件、未来两周日程、联系人姓名、网盘根目录文件名、笔记标题、任务和指定聊天最近 50 条消息", "邮件主题和可选发件人、日程标题和时间、联系人姓名、文件名、笔记标题、任务名称和进度、聊天发送者与正文及对应时间"):
            reads = String(localized: "可选收件箱近 7 天及新增邮件、未来两周日程、联系人姓名、网盘根目录文件名、笔记标题、任务和指定聊天最近 50 条消息")
            saves = String(localized: "邮件主题和可选发件人、日程标题和时间、联系人姓名、文件名、笔记标题、任务名称和进度、聊天发送者与正文及对应时间")
        case ("miniflux", "云端最近变更的 150 篇星标订阅文章", "文章标题、订阅源、作者、链接、已读状态和变更时间"):
            reads = String(localized: "云端最近变更的 150 篇星标订阅文章")
            saves = String(localized: "文章标题、订阅源、作者、链接、已读状态和变更时间")
        case ("monday", "所选看板第一个人员列中直接分配给我的前 100 个条目", "看板编号、条目名称和更新时间"):
            reads = String(localized: "所选看板第一个人员列中直接分配给我的前 100 个条目")
            saves = String(localized: "看板编号、条目名称和更新时间")
        case ("note-exports", "所选文件夹中的 Markdown 笔记和印象笔记 ENEX 导出文件", "笔记标题、文字正文和导出文件中提供的创建时间"):
            reads = String(localized: "所选文件夹中的 Markdown 笔记和印象笔记 ENEX 导出文件")
            saves = String(localized: "笔记标题、文字正文和导出文件中提供的创建时间")
        case ("notion", "最近编辑的 10 个已授权页面，每页读取前 24 个顶层内容块中的文字", "页面标题、链接、编辑时间和段落、列表等正文摘录，最多 4096 字"):
            reads = String(localized: "最近编辑的 10 个已授权页面，每页读取前 24 个顶层内容块中的文字")
            saves = String(localized: "页面标题、链接、编辑时间和段落、列表等正文摘录，最多 4096 字")
        case ("obsidian", "所选本地库及子目录中最近修改的 100 篇 Markdown 笔记，每篇最多 256 千字节", "笔记在库内的相对路径、笔记正文和修改时间"):
            reads = String(localized: "所选本地库及子目录中最近修改的 100 篇 Markdown 笔记，每篇最多 256 千字节")
            saves = String(localized: "笔记在库内的相对路径、笔记正文和修改时间")
        case ("pagerduty", "美国区近 30 天创建、仍指派给我的最近 100 起已触发或已确认的事件", "事件标题、服务名、创建时间、处理状态和紧急程度"):
            reads = String(localized: "美国区近 30 天创建、仍指派给我的最近 100 起已触发或已确认的事件")
            saves = String(localized: "事件标题、服务名、创建时间、处理状态和紧急程度")
        case ("pinboard", "当前账号最近收藏的 50 条网页书签", "标题、网页链接、标签、备注正文和收藏时间"):
            reads = String(localized: "当前账号最近收藏的 50 条网页书签")
            saves = String(localized: "标题、网页链接、标签、备注正文和收藏时间")
        case ("pipedrive", "Pipedrive 中由我负责、最近更新的 100 项销售活动", "活动主题、类型、完成状态、到期日和更新时间"):
            reads = String(localized: "Pipedrive 中由我负责、最近更新的 100 项销售活动")
            saves = String(localized: "活动主题、类型、完成状态、到期日和更新时间")
        case ("pushbullet", "Pushbullet 最近 50 条有效推送中，我发给自己的明文笔记和链接", "标题、笔记正文、链接和发送时间"):
            reads = String(localized: "Pushbullet 最近 50 条有效推送中，我发给自己的明文笔记和链接")
            saves = String(localized: "标题、笔记正文、链接和发送时间")
        case ("raindrop", "Raindrop 最近 50 条网页收藏，按添加者筛选本人记录，缺少添加者时按所有者筛选", "网页标题、链接、标签、备注和收藏时间"):
            reads = String(localized: "Raindrop 最近 50 条网页收藏，按添加者筛选本人记录，缺少添加者时按所有者筛选")
            saves = String(localized: "网页标题、链接、标签、备注和收藏时间")
        case ("readwise", "Readwise 近 7 天更新的划线，最多 100 条", "划线原文、个人笔记、标签、划线时间和回看链接"):
            reads = String(localized: "Readwise 近 7 天更新的划线，最多 100 条")
            saves = String(localized: "划线原文、个人笔记、标签、划线时间和回看链接")
        case ("readwisereader", "Readwise Reader 近 7 天更新的文章，最多 100 篇", "标题、作者、原文链接、所在列表、个人笔记和收藏时间"):
            reads = String(localized: "Readwise Reader 近 7 天更新的文章，最多 100 篇")
            saves = String(localized: "标题、作者、原文链接、所在列表、个人笔记和收藏时间")
        case ("rescuetime", "RescueTime 过去 14 个完整自然日的时间汇总", "日期、记录总时长、效率评分、高效和分心时间占比"):
            reads = String(localized: "RescueTime 过去 14 个完整自然日的时间汇总")
            saves = String(localized: "日期、记录总时长、效率评分、高效和分心时间占比")
        case ("safari", "自行准备的 Safari Bookmarks.plist 副本中带添加日期的阅读列表条目", "网页标题、链接和加入阅读列表的时间"):
            reads = String(localized: "自行准备的 Safari Bookmarks.plist 副本中带添加日期的阅读列表条目")
            saves = String(localized: "网页标题、链接和加入阅读列表的时间")
        case ("sentry", "所选 Sentry 组织中，近 14 天出现且分配给我的未解决问题，最多 100 项", "问题标题、短编号、严重级别、状态和最近出现时间"):
            reads = String(localized: "所选 Sentry 组织中，近 14 天出现且分配给我的未解决问题，最多 100 项")
            saves = String(localized: "问题标题、短编号、严重级别、状态和最近出现时间")
        case ("simpread", "本机简悦同步助手中近 7 天加入稍后读的网页，最近 150 条", "网页标题、链接、保存时间和前 20 个标签"):
            reads = String(localized: "本机简悦同步助手中近 7 天加入稍后读的网页，最近 150 条")
            saves = String(localized: "网页标题、链接、保存时间和前 20 个标签")
        case ("siyuan", "本机思源笔记中，所选笔记本最近更新的 30 篇文档", "文档标题、带格式的笔记正文和更新时间"):
            reads = String(localized: "本机思源笔记中，所选笔记本最近更新的 30 篇文档")
            saves = String(localized: "文档标题、带格式的笔记正文和更新时间")
        case ("slack", "所选 Slack 频道导出文件中的成员文字消息", "频道、发送者编号、消息正文和发送时间"):
            reads = String(localized: "所选 Slack 频道导出文件中的成员文字消息")
            saves = String(localized: "频道、发送者编号、消息正文和发送时间")
        case ("slack-live", "所选 Slack 频道最近 15 条消息中的成员文字消息", "频道、发送者编号、消息正文和发送时间"):
            reads = String(localized: "所选 Slack 频道最近 15 条消息中的成员文字消息")
            saves = String(localized: "频道、发送者编号、消息正文和发送时间")
        case ("splitwise", "Splitwise 最近 50 笔账单中我付款或参与分摊的账单", "账单说明、日期、币种、我的实付和应摊金额"):
            reads = String(localized: "Splitwise 最近 50 笔账单中我付款或参与分摊的账单")
            saves = String(localized: "账单说明、日期、币种、我的实付和应摊金额")
        case ("spotify", "所选 Spotify 扩展播放历史文件中有播放时长的常规模式歌曲和播客", "歌曲或单集标题、艺人或节目名、播放时间和收听时长"):
            reads = String(localized: "所选 Spotify 扩展播放历史文件中有播放时长的常规模式歌曲和播客")
            saves = String(localized: "歌曲或单集标题、艺人或节目名、播放时间和收听时长")
        case ("strava", "所选 Strava 英文活动导出表中的运动记录", "运动名称、类型、开始时间和总用时"):
            reads = String(localized: "所选 Strava 英文活动导出表中的运动记录")
            saves = String(localized: "运动名称、类型、开始时间和总用时")
        case ("table-exports", "所选文件夹顶层的 CSV 和 TSV 表格，逐行读取", "每行的全部列名和单元格内容，以及可识别的日期"):
            reads = String(localized: "所选文件夹顶层的 CSV 和 TSV 表格，逐行读取")
            saves = String(localized: "每行的全部列名和单元格内容，以及可识别的日期")
        case ("task-feed", "所选文件夹顶层由自动化任务写入的 .posfeed 记录文件", "来源、标题、记录正文和事件时间"):
            reads = String(localized: "所选文件夹顶层由自动化任务写入的 .posfeed 记录文件")
            saves = String(localized: "来源、标题、记录正文和事件时间")
        case ("telegram", "Telegram 单个会话的普通文字消息。选择完整导出时会读取聊天列表中除验证码专用会话外的所有会话", "会话名称、发送者、消息正文和发送时间"):
            reads = String(localized: "Telegram 单个会话的普通文字消息。选择完整导出时会读取聊天列表中除验证码专用会话外的所有会话")
            saves = String(localized: "会话名称、发送者、消息正文和发送时间")
        case ("tencent-meeting", "腾讯会议近 7 天的历史、昨天至未来 7 天的安排，以及最近 3 份可读录制中分给我的待办", "会议主题、起止时间、状态和每份录制中前 20 条个人待办正文"):
            reads = String(localized: "腾讯会议近 7 天的历史、昨天至未来 7 天的安排，以及最近 3 份可读录制中分给我的待办")
            saves = String(localized: "会议主题、起止时间、状态和每份录制中前 20 条个人待办正文")
        case ("things", "本机 Things 所选项目中最近修改的 100 项任务", "任务标题、状态、截止日期、完成时间和修改时间"):
            reads = String(localized: "本机 Things 所选项目中最近修改的 100 项任务")
            saves = String(localized: "任务标题、状态、截止日期、完成时间和修改时间")
        case ("ticktick", "TickTick 收件箱和最多 20 个项目中，我的未完成任务及近 7 天完成的任务", "标题、状态、开始和截止时间。未完成记录即使无变化也会移到最新采集日零点，完成后按实际完成时间另存"):
            reads = String(localized: "TickTick 收件箱和最多 20 个项目中，我的未完成任务及近 7 天完成的任务")
            saves = String(localized: "标题、状态、开始和截止时间。未完成记录即使无变化也会移到最新采集日零点，完成后按实际完成时间另存")
        case ("todoist", "Todoist 前 100 项待办中分给我或由我创建且未指派的任务。个人令牌可写，插件仅读取", "任务标题、说明前 4096 字、截止日期和更新时间，缺少更新时间时用创建时间"):
            reads = String(localized: "Todoist 前 100 项待办中分给我或由我创建且未指派的任务。个人令牌可写，插件仅读取")
            saves = String(localized: "任务标题、说明前 4096 字、截止日期和更新时间，缺少更新时间时用创建时间")
        case ("toggl", "Toggl Track 中近 7 天内开始并结束的个人计时记录。个人令牌可写，插件仅读取", "计时说明、开始时间、结束时间和持续时长"):
            reads = String(localized: "Toggl Track 中近 7 天内开始并结束的个人计时记录。个人令牌可写，插件仅读取")
            saves = String(localized: "计时说明、开始时间、结束时间和持续时长")
        case ("trae", "连接后，本机 TRAE 国内版各工作区中新完成的问答，每次最多读取 512 轮", "提问正文、界面可见的回答正文和本机接收时间"):
            reads = String(localized: "连接后，本机 TRAE 国内版各工作区中新完成的问答，每次最多读取 512 轮")
            saves = String(localized: "提问正文、界面可见的回答正文和本机接收时间")
        case ("transcript-exports", "所选文件夹顶层的 SRT 和 WebVTT 字幕文件", "文件名、逐段字幕正文和每段在音视频中的起止时间"):
            reads = String(localized: "所选文件夹顶层的 SRT 和 WebVTT 字幕文件")
            saves = String(localized: "文件名、逐段字幕正文和每段在音视频中的起止时间")
        case ("trello", "Trello 中我参与且最近有活动的 100 张未归档卡片", "标题、说明前 4096 字、截止时间、到期完成状态、卡片链接和最近活动时间"):
            reads = String(localized: "Trello 中我参与且最近有活动的 100 张未归档卡片")
            saves = String(localized: "标题、说明前 4096 字、截止时间、到期完成状态、卡片链接和最近活动时间")
        case ("v2ex", "V2EX 最新一页通知中，回复我或提及我的主题提醒", "提醒类型、主题标题或编号、主题链接和通知时间，不含回复正文或发件人资料"):
            reads = String(localized: "V2EX 最新一页通知中，回复我或提及我的主题提醒")
            saves = String(localized: "提醒类型、主题标题或编号、主题链接和通知时间，不含回复正文或发件人资料")
        case ("vnote", "所选文件夹顶层 VNote 计划表中的未完成任务和近 30 天完成的任务", "任务标题、状态、重要标记、截止日、我的一天日期、创建和完成时间"):
            reads = String(localized: "所选文件夹顶层 VNote 计划表中的未完成任务和近 30 天完成的任务")
            saves = String(localized: "任务标题、状态、重要标记、截止日、我的一天日期、创建和完成时间")
        case ("wakatime", "WakaTime 近 7 天有编码活动的每日统计", "日期、当天编码总时长和各编程语言的用时"):
            reads = String(localized: "WakaTime 近 7 天有编码活动的每日统计")
            saves = String(localized: "日期、当天编码总时长和各编程语言的用时")
        case ("wanikani", "WaniKani 近 7 天复习统计有更新的汉字、部首和词汇，最多 100 项", "学习项名称、类型、释义和读音各自累计答对与答错次数、更新时间"):
            reads = String(localized: "WaniKani 近 7 天复习统计有更新的汉字、部首和词汇，最多 100 项")
            saves = String(localized: "学习项名称、类型、释义和读音各自累计答对与答错次数、更新时间")
        case ("webex", "Webex 近 7 天的首批 100 场会议中，我主持且已结束的会议", "会议标题、实际开始和结束时间"):
            reads = String(localized: "Webex 近 7 天的首批 100 场会议中，我主持且已结束的会议")
            saves = String(localized: "会议标题、实际开始和结束时间")
        case ("wecom", "企业微信中我参与的个人日程（前 3 天至后 7 天）和近 14 天新建、由我创建或分给我的待办", "日程标题与起止时间，待办标题、我的角色、状态、截止时间和更新时间"):
            reads = String(localized: "企业微信中我参与的个人日程（前 3 天至后 7 天）和近 14 天新建、由我创建或分给我的待办")
            saves = String(localized: "日程标题与起止时间，待办标题、我的角色、状态、截止时间和更新时间")
        case ("weflow", "本机 WeFlow 中授权并启用的微信会话，首次读取可用历史，随后同步新消息", "会话、发送者、发送时间、消息正文、已有语音转写和原始消息记录"):
            reads = String(localized: "本机 WeFlow 中授权并启用的微信会话，首次读取可用历史，随后同步新消息")
            saves = String(localized: "会话、发送者、发送时间、消息正文、已有语音转写和原始消息记录")
        case ("whatsapp", "所选 WhatsApp 聊天导出文件中的文字消息，按连接时 Mac 的时区和所选日期顺序解析", "会话名称、发送者、消息正文和发送时间"):
            reads = String(localized: "所选 WhatsApp 聊天导出文件中的文字消息，按连接时 Mac 的时区和所选日期顺序解析")
            saves = String(localized: "会话名称、发送者、消息正文和发送时间")
        case ("wordpress", "授权的 WordPress 站点中，我最近发布且可直接阅读的 20 篇文章", "文章标题、纯文本摘要和发布时间"):
            reads = String(localized: "授权的 WordPress 站点中，我最近发布且可直接阅读的 20 篇文章")
            saves = String(localized: "文章标题、纯文本摘要和发布时间")
        case ("wrike", "Wrike 中由我负责、最近更新的 100 项任务", "任务标题、状态、重要程度和更新时间"):
            reads = String(localized: "Wrike 中由我负责、最近更新的 100 项任务")
            saves = String(localized: "任务标题、状态、重要程度和更新时间")
        case ("youtube", "所选 YouTube 观看历史导出文件中带视频链接的观看记录", "视频标题、频道名、视频链接和观看时间"):
            reads = String(localized: "所选 YouTube 观看历史导出文件中带视频链接的观看记录")
            saves = String(localized: "视频标题、频道名、视频链接和观看时间")
        case ("yuque", "所选语雀知识库近 7 天更新的前 100 篇文档中，由我最后编辑的已发布文档", "文档标题和正文更新时间，按文档 ID 更新记录，不含正文或编辑历史"):
            reads = String(localized: "所选语雀知识库近 7 天更新的前 100 篇文档中，由我最后编辑的已发布文档")
            saves = String(localized: "文档标题和正文更新时间，按文档 ID 更新记录，不含正文或编辑历史")
        case ("zhihu", "知乎上我最近发布的 50 条回答、提问、文章、想法和视频", "标题、内容摘要、原文链接和发布时间"):
            reads = String(localized: "知乎上我最近发布的 50 条回答、提问、文章、想法和视频")
            saves = String(localized: "标题、内容摘要、原文链接和发布时间")
        case ("zoho-office", "按选择读取 Zoho 收件箱、默认日历前 7 天至后 14 天的日程、个人任务和笔记", "各项标题和时间、可选的邮件发件人、日程起止时间、任务状态与截止日、任务说明和笔记正文"):
            reads = String(localized: "按选择读取 Zoho 收件箱、默认日历前 7 天至后 14 天的日程、个人任务和笔记")
            saves = String(localized: "各项标题和时间、可选的邮件发件人、日程起止时间、任务状态与截止日、任务说明和笔记正文")
        case ("zoom", "Zoom 近 7 天的首批 100 条过往日程中，主持人是我的预约会议和固定时间的周期会议", "会议主题、计划开始时间和预定时长，无法确认会议是否召开或我是否出席"):
            reads = String(localized: "Zoom 近 7 天的首批 100 条过往日程中，主持人是我的预约会议和固定时间的周期会议")
            saves = String(localized: "会议主题、计划开始时间和预定时长，无法确认会议是否召开或我是否出席")
        case ("zotero", "Zotero 个人文库中最近修改的 150 条书籍、论文、报告和网页等文献", "题名、作者、刊物、发表日期、文献标识、标签、摘要和修改时间"):
            reads = String(localized: "Zotero 个人文库中最近修改的 150 条书籍、论文、报告和网页等文献")
            saves = String(localized: "题名、作者、刊物、发表日期、文献标识、标签、摘要和修改时间")
        case ("zotero-local", "本机 Zotero 个人文库最近新增、修改、阅读或批注的 150 条文献", "题名、类型、作者、刊物、日期、文献标识、添加与修改时间、最近阅读与批注时间、批注和高亮及笔记数量"):
            reads = String(localized: "本机 Zotero 个人文库最近新增、修改、阅读或批注的 150 条文献")
            saves = String(localized: "题名、类型、作者、刊物、日期、文献标识、添加与修改时间、最近阅读与批注时间、批注和高亮及笔记数量")
        default: return original
        }
        return HubDisclosure(reads: reads, saves: saves, example: original.example)
    }
}

extension HubSource {
    var displayIssue: String { HubCatalogLabels.message(issue) }
}

extension HubEntry {
    var displayReason: String { HubCatalogLabels.message(reason) }
    var displayPublicationIssue: String? { publicationIssue.map(HubCatalogLabels.message) }

    var displayDisclosure: HubDisclosure? {
        guard source.isDefault, !isLocal, listing == nil, publisherUnknown != true else { return disclosure }
        return HubCatalogLabels.scope(disclosure, for: package.id)
    }

    var displayInstalledDisclosure: HubDisclosure? {
        guard source.isDefault, !isLocal, installedListing == nil, publisherUnknown != true else { return installedDisclosure }
        return HubCatalogLabels.scope(installedDisclosure, for: package.id)
    }
}
