<div align="center">

# Codex Pulse

在 Mac 菜单栏看 Codex 跑得多快，点开看本周还剩多少额度。

[下载 macOS 版](https://github.com/Miical/codex-pulse/releases/download/v2.0.0-beta.2/Codex-Pulse-2.0.0-beta.2-macOS-arm64.zip) · [v2.0.0-beta.2 更新说明](https://github.com/Miical/codex-pulse/releases/tag/v2.0.0-beta.2) · [从源码构建](#从源码构建)

<img src="docs/overview.png" width="752" alt="浅色和深色面板，展示总速率、今日用量、14 天额度消耗、重置预测、最近对话与模型统计">

<sub>浅色为运行中，深色为空闲。面板使用示例数据渲染，菜单栏和背景为示意。</sub>

</div>

## 开始使用

需要 **Apple Silicon Mac、macOS 14 或更高版本**，以及在本机运行的 Codex。

1. 下载并解压 ZIP，把 `Codex Pulse.app` 拖到「应用程序」。升级前先从旧版面板右下角退出。
2. 打开应用。菜单栏出现 `0 token/s` 就表示已启动，应用没有独立主窗口。
3. 在 Codex 里发起任务。点击菜单栏读数打开面板，悬停在对话上查看首 Token 等待时间、上下文、缓存命中率和均速。

> 预发布版采用本机临时签名，未经 Apple 公证。macOS 可能拦截首次启动。可从同一发布页下载 `SHA256SUMS.txt`，在 ZIP 所在目录运行 `shasum -a 256 -c SHA256SUMS.txt` 校验文件，或自行构建。

## 怎么读这些数字

**菜单栏**每秒检查一次本机记录。多个对话同时运行时，读数是各路有效速率之和。等待下一次更新时，数字和单位会显示流光。全部任务结束后归零。最近活跃对话可横向滚动，最多显示六个。

| 面板指标 | 统计范围 | 计算方式 |
| --- | --- | --- |
| 今日用量 | 这台 Mac | 从本地零点起，汇总会话、子任务和归档记录，按响应 ID 去重。包含输入、缓存命中的输入和输出。 |
| 周额度 | 当前账号 | 优先通过本机 Codex 客户端查询，查询失败时回退到已有快照。 |
| 每日消耗 | 本机观测到的账号额度 | 最近 14 个自然日，按同一周期相邻两天末次已用百分比之差估算，单位为百分点。悬停查看观测时段。 |
| 预计日均可用 | 当前剩余额度 | 用剩余额度除以距重置的天数，不足一天按一天算。正常重置和有效预测取较早者。 |
| 近 7 天模型 | 这台 Mac | 按模型、Fast 或标准模式、推理档位分组，按有效测速样本的输出 Token 占比降序排列。均速为总输出量除以累计请求时长。 |

**多台电脑共用账号时**，其他设备的消耗会反映在账号额度里。例如昨天最后一次已用 10%，今天已用 36%，今天就显示 26 个百分点。两次读数之间的变化归到后一天，无法精确拆分午夜前后的消耗。重置当天按周窗口推算起点，只计新周期。缺少前一天记录时只计日内首末差，无法计算时显示「—」。同一窗口的实时读数会参与统计，仅在运行期间保留，重启后从本机日志恢复历史。

**模型旁的「未记录」**表示没有可靠的模式标签。它单独参与占比计算，避免把无法识别的请求算进标准模式。模型占比只看输出 Token，不能据此推算套餐扣减比例。

**重置预测**来自第三方 [Codex 观测站](https://codex.gussuriworks.com/zh)。24h 和 48h 表示相应时段内的预测概率。观测站标记数据过期或上次检查已超过 30 分钟时，日均预算只采用账号正常重置时间。

## 速度如何计算

- **请求均速**用输出 Token 除以请求耗时，包含等待和推理，尽量扣除工具执行时间。对话详情提供近 15 和 30 分钟的加权均速。
- **正文均速**取同一模型和推理档位最近五次合格的正文输出，排除工具调用，扣除推理 Token 后按正文时长加权。
- **流式估算**在收到兼容的本地桌面事件时，用离线词表估算可见文字的生成速度。该功能仍在实验中，事件不可用时自动回到日志统计。

## 数据与隐私

Pulse 读取 `~/.codex/` 下的 `sessions/`、`archived_sessions/`、`session_index.jsonl` 和 `logs_2.sqlite`，运行期间尝试通过 `ipc/ipc.sock` 订阅活跃桌面对话。正文只在内存中处理。

模式缓存位于 `~/Library/Caches/com.github.Miical.codex-pulse/`，仅包含会话 ID、轮次 ID、模式和时间戳。刷新时清理超过七天的标签。

打开面板时，Pulse 通过已登录的 Codex 客户端查询账号额度，并向观测站请求公开预测。不会把会话正文、账号信息或模式缓存发给观测站。客户端的日志格式和本地事件协议变化可能影响部分读数。

## 从源码构建

安装 Swift 6 工具链和 macOS SDK 后运行以下命令。

```bash
git clone https://github.com/Miical/codex-pulse.git
cd codex-pulse
bash Source/build.sh
open "Codex Pulse.app"
```

以下自检只使用模拟数据。去掉 `--synthetic-only` 会额外扫描本机日志、更新模式缓存并输出统计摘要。

```bash
"./Codex Pulse.app/Contents/MacOS/Pulse" --check --synthetic-only
```

## 许可与致谢

Codex Pulse 是独立开发的非官方工具，采用 [MIT + NO CLAUDE 许可证（MITNC-1.0）](LICENSE)。第 2 条列明的排除方（包括 Anthropic 及其关联方）不获授权。其他用户可按条款商用、修改和分发，分发时须保留版权与许可声明，并延续第 2 条的限制。

测速方法和界面参考了 [CodexSpeed](https://github.com/Lmq1111/CodexSpeed)、[CodexTPS](https://github.com/strobil/CodexTPS)、[Codex Token Bar](https://github.com/hututuo/codex-token-bar) 和 [Tokometer](https://github.com/dzeveckij/tokometer)。离线 [o200k_base 词表](https://openaipublic.blob.core.windows.net/encodings/o200k_base.tiktoken) 来自 OpenAI，参见 [tiktoken 许可声明](Source/tiktoken-LICENSE.txt)。
