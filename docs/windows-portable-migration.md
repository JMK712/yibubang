# Windows 便携版 ZIP 迁移

适合**同一台电脑、同一 Windows 账户**，将下载的新版本替换到原解压目录。不用启动旧程序的更新界面，也不用重新设置多设备同步。另有应用内自动更新，两者不要同时使用。

## 查包与预览（不写入）

在项目目录或独立的 PowerShell 终端运行（不要在安装目录中运行）：

```powershell
.\scripts\migrate-windows-portable.ps1
.\scripts\migrate-windows-portable.ps1 -SearchDirectory 'D:\yibubang-builds'
.\scripts\migrate-windows-portable.ps1 -Zip 'D:\yibubang-builds\chosen.zip' -InstallDirectory 'D:\Apps\yibubang'
```

默认查 Windows 的「下载」目录；也可指定其他目录。仅检查根目录与向下两级、跳过符号链接和联接。表格按版本和构建号排列，显示 ZIP 路径、提交和时间。支持新版 `yibubang-windows-v2.2.6+216-<sha12>-r1.zip`，优先读取内含 `yibubang-build.json`；旧格式如 `yibubang-dev-build-v2.2.5-46241937035.1-windows-x64.zip` 从文件名识别版本。没有可靠标签的旧包留空，不猜版本。可加 `-Json` 供 Codex 读取。

## 明确选包后替换

先关闭所有医不帮窗口和相关同步操作，选定健康的新版本 ZIP。把可信的**整包** SHA-256（如取包结果发布的校验值，不是提交 SHA）传给工具：

```powershell
.\scripts\migrate-windows-portable.ps1 -Zip 'D:\yibubang-builds\chosen.zip' -InstallDirectory 'D:\Apps\yibubang' -ExpectedSha256 '<64 位 SHA-256>' -Apply
```

不带 `-Apply` 不修改；`-Apply -WhatIf` 也只预览。脚本不会帮你关闭或启动应用，不会读取或复制同步或登录凭据。它检查 ZIP 结构和可信校验值，拒绝已能识别的降级；在同一磁盘的旁边目录解压，复制并核对便携数据，再替换安装目录。空间需能同时保留旧安装和新安装。原文件全保留在结果里列出的 `Backup` 同级目录。启动后请先检查题库、做题记录、笔记和同步设备，再决定是否清理备份。

- 应用安装目录中的 `.dart_tool\sqflite_common_ffi\databases` **确实是便携版运行数据**。迁移仅复制这个子目录，保留题库、`user_data.sqlite`、尚未同步的队列、SQLite 的 WAL/SHM 和旧库迁移备份。其他 `.dart_tool` 内容（例如编译缓存）不复制到新版，仍留在完整备份里。
- 同一 Windows 账户的 AppData 不变：它保存应用偏好、同步设备登记和游标等状态，以及写入应用支持目录的附件。迁移不会导出令牌、把设备身份复制到别台机器，或验证线上同步是否成功。
- 数据路径取决于应用启动时的工作目录，而不只是 EXE 所在目录。如果快捷方式设置了独立的「起始位置」或其他外部数据目录，该外部位置**不搬动**；继续沿用原快捷方式和「起始位置」。若不能确认旧版从哪里读取数据，先只预览，别把另一个目录的题库合进去。额外放在安装目录的文件保留在备份，不合并进新程序包。
- 如果新版打不开，退出应用，先把新目录改名，再将备份改回原目录名。备份是迁移前快照；如果已经用新版新增记录，应先备份/导出新版新增数据，不要指望旧版自动合并。

合成夹具自测：`.\scripts\tests\migrate-windows-portable.test.ps1`。
