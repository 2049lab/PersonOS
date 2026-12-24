# PersonOS 本地照片与视频

第一步只做 iPhone 到这台 Mac 的单向复制。手机走已信任的 USB 连接，按 DCIM 中能实际读取的文件统计。照片、实况照片的动态部分、独立视频和对应的编辑描述文件都按原格式保存。文件名可以提示关联，不能单独确认实况照片身份。

照片和视频原件保存在用户主目录的 Pictures/PersonOS/Originals 下。索引、进度和校验信息保存在同一本地库内。用户拔线、关闭网络后仍然能读取已经复制成功的文件。导入工具不使用外部服务，不需要登录 PersonOS，不修改或删除手机内容。个人资料不进入代码仓库。

导入时先核算容量，逐个写临时文件，校验字节数和 SHA-256 后登记。断线后可重新扫描并跳过已经核验的内容。以本次实际可读取的目录为准，不把 USB 目录宣称为完整的 iCloud 照片图库。

## 时间线如何读取

客户端以只读方式打开 `~/Pictures/PersonOS/Photos.sqlite3`，按日期查询 `timeline_media`。标题、备注及移除状态单独保存在 PersonOS 本机库的 `media_edits` 中。临时视图 `visible_media` 按媒体 ID 合并编辑信息，并在查找、日期查询和统计前排除已移除项。不需要启动服务、连接手机或访问网络。

```sql
SELECT id, kind, local_time, time_source, path, duration_ms, live_path, edit_path
FROM timeline_media
WHERE local_time >= :day_start AND local_time < :next_day_start
ORDER BY local_time DESC, id DESC;
```

两个日期参数均为本地日历时间，格式为 `YYYY-MM-DDTHH:MM:SS`。客户端以 `~/Pictures/PersonOS` 为根目录解析相对路径。只读根目录下的原件，拒绝越界路径。

- 一条照片记录对应一个静态图片文件。相同文件名可能出现在不同目录。独立记录保留各自出处，不能只按文件名去重。
- 优先用 EXIF 原始拍摄时间。有时区时 `time_source` 为 `exif_with_offset`，`occurred_at` 为 Unix 秒。没有时区时保留原始钟表时间，标为 `exif_local`，绝对时刻留空。
- `kind` 为 `video` 的独立视频带有毫秒时长 `duration_ms`。优先读取 QuickTime 创建时间，按是否有时区分别标为 `quicktime_with_offset` 和 `quicktime_local`。视频容器时间可能反映导出时间。
- 缺少拍摄时间才使用手机文件的创建或修改时间，分别标为 `file_created` 和 `file_modified`。导入时间 `imported_at` 单独保存。文件时间不等于拍摄时间，导入照片也不能推断拍摄者。
- 只有静态图片和 MOV 内部的内容标识都一致时才填写 `live_path`，其余同名候选保留在 `timeline_photos.movie_candidate`。`edit_path` 指向编辑描述文件。二者都不单独算一次活动。
- `files` 保存原始文件路径、长度、哈希和来源，`image_info` 只保存时间、方向、尺寸、配对标识及可读状态。导入本身不进行场景理解、人物识别或远程同步。

此处是本地导入的读取约定。PersonOS Mac 本地版已接入，Kristal 尚未读取这份数据。
