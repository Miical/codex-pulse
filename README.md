# Codex Pulse

一款为 Codex Desktop 制作的轻量 macOS 菜单栏工具。用一行数字看输出速度，点开面板查看正文均速、首 Token 延迟、上下文占用和今日用量。

**Apple Silicon · macOS 14+ · SwiftUI + AppKit · 本地统计**

## 菜单栏怎么看

| 显示 | 含义 |
| --- | --- |
| 旋转圆环 | 任务正在运行，尚无有效数据或已连续 6 秒没有新读数 |
| `52.3 token/s` | 最近一次请求的平均输出速度，或可用时的流式正文估算 |
| `0 token/s` | 任务已完成或取消 |

面板右侧展示最近 24 次请求。展开「详情」可查看近 15 和 30 分钟的均速、缓存命中率和本地日志中可用的额度重置时间。默认跟随最近活跃的桌面主会话，也可以按目录和会话编号固定。

## 从源码运行

需要 Xcode Command Line Tools 和 Swift 6。可以用 `xcode-select --install` 安装开发工具。

```bash
git clone https://github.com/Miical/codex-pulse.git
cd codex-pulse
bash Source/build.sh
open "Codex Pulse.app"
```

应用采用本机临时签名。移动应用时，把同目录的 [使用说明.txt](使用说明.txt) 一起移动，以便在面板中打开帮助。无需额外安装 Python、Node.js 或 Swift 包。

### 验证构建

```bash
codesign --verify "Codex Pulse.app"
"./Codex Pulse.app/Contents/MacOS/Pulse" --check
```

自检覆盖菜单栏状态、分词和加权均速。随后会读取本机日志并在终端显示汇总数据。分享终端输出前请检查是否包含不想公开的用量信息。

## 测速口径

- **请求均速**用已确认的输出 Token 除以有效请求时长，包含首 Token 等待和推理，尽量排除工具执行时间。每秒检查一次日志，读数通常在请求结算后更新。
- **正文均速**只计入有效的正文时间段，排除含工具调用的请求并扣除推理 Token。按同一会话、模型和推理强度选取最近 5 个合格样本，用合计 Token 数除以合计时长。
- **流式正文估算（实验性）**在桌面事件可用时，使用本地 o200k 词表估算可见文本增量。该路径仅通过模拟事件测试，真实桌面版本的兼容性尚未确认。连接失败时自动回到日志统计。

上述指标受客户端缓冲与日志写入时机影响，不能用作精确计费依据。详见[完整说明](使用说明.txt)。

## 隐私与数据源

应用读取本机 `~/.codex/sessions`、`~/.codex/archived_sessions` 下的 JSONL 文件。活跃时会尝试通过本机 Unix 套接字 `~/.codex/ipc/ipc.sock` 订阅对应会话的桌面事件。正文只在内存中处理。应用不主动上传数据，不需要 API 密钥，不修改 Codex 的配置或遥测设置。Codex 内部格式变化可能导致部分指标失效。

## 参考与第三方资源

指标与交互设计参考 [CodexSpeed](https://github.com/Lmq1111/CodexSpeed)、[CodexTPS](https://github.com/strobil/CodexTPS)、[Codex Token Bar](https://github.com/hututuo/codex-token-bar) 和 [Tokometer](https://github.com/dzeveckij/tokometer)。

随仓库提供的 [o200k_base 词表](https://openaipublic.blob.core.windows.net/encodings/o200k_base.tiktoken) 来自 OpenAI。参见 [tiktoken 许可声明](Source/tiktoken-LICENSE.txt)。本项目为独立开发的非官方工具。

## 许可证

Codex Pulse 采用 [MIT 许可证](LICENSE)。第三方资源保留各自的版权和许可声明。
