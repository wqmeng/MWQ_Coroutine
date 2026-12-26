# MWQ_Coroutine 项目规则

[英文主文档](AGENTS.md)

本规则适用于本仓库的代码、测试、示例和文档。文档规则覆盖本文件、README、实施计划和进度报告。

## 文件命名与语言

- 每份项目文档在同一目录保存两个版本。英文主文档保留原文件名和扩展名，中文补充版在扩展名前加 `_CN`。
- 主文档使用纯英文，包括标题、表格、链接文字、图示和示例中的说明性注释。指向中文版的链接文字也使用英文。
- 补充版使用中文。标识符、路径、API 名称和命令与英文版保持一致。

| 英文主文档 | 中文补充版 |
|---|---|
| `AGENTS.md` | `AGENTS_CN.md` |
| `README.md` | `README_CN.md` |
| `docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN.md` | `docs/MWQ_COROUTINE_IMPLEMENTATION_PLAN_CN.md` |

## 双语同步

- 以英文主文档为准。先修订英文版，在同一次改动中同步中文补充版。
- 两版的需求、里程碑、任务状态、示例和验证结果保持一致。如有差异，按英文版校正中文版。
- 交付前检查两个版本是否齐全、主文档是否为纯英文，并核对两版的链接是否指向预期文件。

## 每一步提交并核对版本后再继续

一步指一项可独立验证的改动。较大的清单项应拆成多个步骤。每一步只要改动了本仓库的文件，就自动执行以下流程，无需等待用户再次要求提交。

1. 运行本步所需的检查，在中英文实施计划中同步记录进度和验证结果。任务满足全部验收条件后才能勾选。
2. 仅暂存本步涉及的代码、测试和相关文档，核对暂存差异及文件编码，保留无关改动。
3. 每步单独创建一条中英文双语 Conventional Commit。注明里程碑和具体步骤，逐文件说明改动原因，记录检查项目及结果。不得合并多个独立步骤提交。
4. 推送到当前分支的上游（目前为 `origin/main`），确认远程分支已包含该提交。汇报步骤、短提交号和验证结果，便于用户通过 `git show <commit>` 查看该版本。

只有验证、提交和推送均成功后，才能开始下一步。任何环节失败时，保留改动，解决问题后重试。仍有阻塞时如实报告。禁止强制推送或压缩已发布的步骤提交。

## 内存管理与低分配路径

- 在调度、唤醒、定时和协程帧热路径上尽量减少运行时堆内存分配。
- 优先采用环形缓存队列、预分配槽位数组或定长分块对象内存池（`TCoroBlockPool`），以及函数栈上的值记录（`TCoroHandle`、`TCoroWaitToken`、`TCoroContext`、`TCoroTimerEntry`、`TCoroInboxEvent`、`TCoroErrorSnapshot`）。
- 充分利用类型化指针与只读指针访问（例如 `PCoroContext`、`PCoroWaitBranch`、`TCoroFuture.PeekError`）减少结构体与字符串复制，提高内存复用率；必须明确指针生命周期，禁止长期持有可能搬迁数组的内部元素指针。
- 有界扇出操作（如 `TCoroEvent.Signal`、`WaitAll`/`WaitAny` 清理）优先使用小型栈上缓冲数组，仅超出栈上限时才回退到堆分配。
- 对启动时已知容量上限的结构提供 `Reserve` 预留入口，确保稳态运行不触发扩容分配。
- 将对象块归还空闲链表前须先对托管字段执行 `Finalize`，且内存池扩容时必须保持既有块地址稳定。

## Delphi 代码注释

- 编写或修改代码时，同步添加或修订简要的纯英文注释。按需说明设计意图、资源所有权、线程归属或取消行为。遵循 [Delphi 官方注释风格指南](https://docwiki.embarcadero.com/RADStudio/Florence/en/Delphi_Comments)。简短说明使用 `//`，块注释使用 `{ ... }`，避免复述代码。
- 公开声明遵循 [Delphi 官方 XML 文档注释规范](https://docwiki.embarcadero.com/RADStudio/Florence/en/XML_Documentation_Comments)。在声明正上方使用 `/// <summary>...</summary>`，按需补充 `<param name="...">`、`<returns>`、`<exception cref="...">` 和 `<remarks>`。参数名须与声明完全一致，所有 XML 标签都要闭合。

## 源文件编码与换行符

- 新建、修改或生成的 Pascal 源文件（`.pas`、`.pp`、`.inc`、`.dpr`、`.dpk`、`.lpr`）统一使用 **UTF-8 with BOM**。即使内容全为 ASCII，文件开头也必须有且仅有一个 BOM（`EF BB BF`）。
- 工作区内的源码统一使用 **CRLF**（`\r\n`，`0D 0A`）换行。交付前检查 BOM，确保没有单独的 CR 或 LF。Git 在索引中将换行符规范化为 LF，检出时恢复为 CRLF。

## 源码字符串与 Unicode

- 源码中的文本字面量一律使用英文，包括日志、异常、断言、测试消息和窗体属性。禁止在代码或窗体资源中硬编码中文，也不得通过数字转义嵌入中文。中英文文档的代码示例同样遵守英文注释和字符串规则。
- 使用标准 Unicode 字符和 [Unicode 推荐用于通用交换的 Emoji 序列](https://www.unicode.org/reports/tr51/)。保留完整序列，包括变体选择符和连接符。避免使用私用区字形、平台专用字节值和隐式 ANSI 转换。非 ASCII 字面量需在 Delphi 和 FPC 下验证能否完整保留。

## 界面本地化

- 界面标题、提示、对话框、向用户显示的错误等文字，统一在界面层或宿主适配器中通过 [GnuGetText](https://sourceforge.net/p/dxgettext/wiki/ApiReference/) 翻译。共享协程内核保持独立，不引入界面或翻译依赖。
- 将完整英文原文传给 `_()` 或 `gettext()`。先翻译模板，再填入参数，例如 `Format(_('Task %s failed.'), [ATaskName])`。装饰性 Emoji 放在 `msgid` 外，保持英文键稳定。标识符和协议值不翻译。
- 在同一次改动中为各支持语言的 UTF-8 `.po` 文件新增或修订对应条目。`msgid` 与英文原文完全一致，译文写入 `msgstr`，保留格式占位符。检查翻译文件有效性、译文显示和英文回退。
