# Check a selected-file collector

[中文](#中文) · [Try Taskwarrior Done on Mac](../../examples/taskwarrior/README.md) · [Hub author guide](../../Hub/docs/develop.md)

From the PersonOS root with the pinned Hub and Python 3.11+, preview the directory and its ZIP. Review all declared Python files before trusting them. A worker runs with your local user permissions, including when a test gives it a temporary home.

```sh
python3.11 -IB Tests/community/check.py
python3.11 -IB Tests/community/check.py --trust-worker
python3.11 -IB examples/taskwarrior/test_collector.py
python3.11 -IB Tests/community/test_check.py
python3.11 -IB Hub/scripts/connector.py pack examples/taskwarrior taskwarrior-done
```

- **Preview** checks the manifest, disclosure, permissions and ZIP against the Mac package manager. Nothing gets installed or executed.
- **Trusted run** uses temporary directories for installation, fixture replay, edited snapshots, uninstall, ZIP reinstall, upgrade and downgrade rejection. It makes a test-only patch release in scratch space. Pass `--upgrade-zip PATH` for a reviewed higher version with the same ID and permissions.
- **Mac** adds the real market actions, scheduler, grants and Kristal readback. It renders the review, preview and actions offscreen. It never launches the desktop app. Use Xcode and an existing Archive runtime with `bin/python3.11` and Kristal 0.2.3. Omit `--wait-for-poll` for a direct scan of the edit. The test executes both the original worker and its upgrade. Add `--screenshots NEW_DIR` to keep five offscreen previews after success.

```sh
python3.11 -IB Tests/community/check.py --trust-worker --wait-for-poll \
  --archive-runtime "$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3"
```

## Bring your own Hub

Append `--hub PATH --id ID` to the check command. Use a scheduled selected-file worker with `local-client` and `selected-files`, a disclosure and these [synthetic fixtures](../../examples/taskwarrior/fixtures/taskwarrior-done/) in `fixtures/ID/`.

| Input | Expected output |
| --- | --- |
| `input.json` | One nonempty array in `expected.posfeed`, account `demo` |
| `updated.json` | `updated.posfeed` with at least one changed record retaining its source, account and ID |
| Optional `invalid.json` | Nonzero exit, no visible feed |
| Optional `empty.json` | Successful exit, no visible feed |

Keep each fixture small enough for one feed. Additional rows can appear, disappear or stay identical across exports. The Mac check expects two committed batches. Replays, failures, reconnects, reinstalls and a compatible upgrade must leave versions untouched. Keep the same mapping for upgrade tests. For your own release, bump the version and run `Hub/scripts/connector.py update PATH` with Python before checking and packing.

## 中文

[Mac 试用指南](../../examples/taskwarrior/README.zh-CN.md) · [Hub 开发指南](../../Hub/docs/develop.md#中文速览)

在带固定版本 Hub 的 PersonOS 根目录执行上方命令，使用 Python 3.11 及以上版本。第一条只预览市场声明、权限和 ZIP，不安装、不运行采集器。检查所有声明代码后才传 `--trust-worker`，这会以当前用户权限在临时目录试装、重放、对比增量并验证卸载、重装、升级和拒绝降级。临时目录不提供系统级沙箱。

Mac 命令需 Xcode、已有的 `bin/python3.11` 和 Kristal 0.2.3。验收使用正式市场操作、离屏确认页、授权、采集和临时资料库，启动时不打开桌面应用。`--wait-for-poll` 等待一分钟定时检查，省略时直接扫描更新文件。默认在临时目录模拟补丁版本。传 `--upgrade-zip 路径` 可验收已审查的同 ID、同权限、较高版本 ZIP。Mac 测试会运行两个版本。追加 `--screenshots 新目录` 可在通过后保留五张离屏预览。

自己的采集器追加 `--hub 目录 --id 采集器ID`。要求单文件定时采集、`local-client` 和 `selected-files` 权限，以及 `disclosure.json`。按上表在 `fixtures/采集器ID/` 放两组虚构输入和预期数组，账号为 `demo`，每组只输出一个文件。至少编辑一条保持来源、账号和 ID 不变的记录，可同时新增、移出或保留其他行。可选坏数据应失败且无输出，空选择应成功且无输出。预期只有初次及增量两批写入。修改代码后先升版本并用 Python 运行 `Hub/scripts/connector.py update 目录`，再验收和打包。
