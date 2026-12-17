<div align="center">

# Codex Pulse

在 Mac 菜单栏看 Codex 的输出速度。点一下，查看首 Token 延迟、上下文占用和今日用量。

**macOS 14+** · **Apple Silicon** · **本地统计** · **[MIT](LICENSE)**

[下载 v2.0.0-beta.1](https://github.com/Miical/codex-pulse/releases/download/v2.0.0-beta.1/Codex-Pulse-2.0.0-beta.1-macOS-arm64.zip)　·　[预发布说明与校验文件](https://github.com/Miical/codex-pulse/releases/tag/v2.0.0-beta.1)　·　[从源码构建](#从源码构建)

<img src="docs/overview.png" alt="浅色面板显示运行中的 52.3 token/s 和最近请求柱状图，深色面板显示空闲时的 0 token/s" width="756">

<sub>左侧正在运行，右侧已空闲。基于 SwiftUI 面板和示例数据渲染，部分系统控件为示意。</sub>

</div>

## 快速开始

1. 下载并解压 [Apple Silicon 预发布版](https://github.com/Miical/codex-pulse/releases/download/v2.0.0-beta.1/Codex-Pulse-2.0.0-beta.1-macOS-arm64.zip)。如果移动应用，请把同目录的 `使用说明.txt` 一起移动。
2. 打开 `Codex Pulse.app`。它常驻屏幕顶部的菜单栏，不会打开主窗口。
3. 在 Codex Desktop 发起一次任务。点击菜单栏的数字或旋转圆环，就能看到当前会话的统计。

> [!NOTE]
> 预发布版采用临时签名，未经 Apple 公证，macOS 可能拦截首次启动。你可以下载同一版本的 `SHA256SUMS.txt`，在下载目录运行 `shasum -a 256 -c SHA256SUMS.txt` 核对压缩包，也可以从源码构建。

## 看懂菜单栏

| 状态 | 屏幕上会看到什么 |
| --- | --- |
| 等待数据 | 任务刚开始，或连续 6 秒没有新读数时，显示旋转圆环。 |
| 有新读数 | 例如 `52.3 token/s`。面板会标明数据来自请求均速还是实验性的流式估算。 |
| 任务结束或取消 | 下次刷新时归零为 `0 token/s`。面板保留最近一次均速和采样时间。 |

Pulse 每秒检查一次本地记录。Codex 通常在一次模型请求结束后才写入用量，所以长回复期间可能会看到圆环。右侧柱状图展示最近 24 次有效请求，最右侧是最新一次。

<details>
<summary><strong>展开查看详情面板与会话切换</strong></summary>

<p align="center">
  <img src="docs/details.png" alt="详情面板示例，包含会话选择、数据源、模型、15 和 30 分钟均速、缓存命中率及额度重置时间" width="378">
</p>

默认跟随最近活跃的桌面主会话。多个任务同时运行时，点击「详情」，再点「自动跟随」右侧的菜单，按目录名和会话编号后六位固定要看的会话。选择「自动跟随最近活动」即可解除固定。

详情面板还会显示当前模型、近 15 和 30 分钟的请求均速、缓存命中率与今日请求数。只有本地日志包含尚未过期的额度记录时，才会显示剩余额度和重置时间。

</details>

## 为什么有两种速度？

图中的 **52.3 token/s** 是一次请求的均速，包含等待和推理时间。**62.6 token/s** 则来自最近 5 次合格的正文输出。两者统计的时间和样本不同。

| 想了解什么 | 看哪个指标 | 计算方式 |
| --- | --- | --- |
| 发出请求后等了多久 | 首 Token 延迟 | 读取最近已完成轮次的首 Token 等待时间。 |
| 一次请求整体有多快 | 请求均速 | 已确认的输出 Token 数除以请求时长，尽量扣除工具执行时间。 |
| 正文写得有多快 | 正文均速 | 排除含工具调用的请求，扣除推理 Token，再用最近最多 5 次合格样本的正文 Token 总数除以正文总时长。 |
| 这段会话还剩多少空间 | 上下文 | 用最近一次请求的 Token 总量估算上下文窗口占用率。 |
| 今天累计处理了多少 Token | 今日用量 | 从 Mac 当地零点起汇总本机各会话、子任务和归档记录，按响应 ID 去重。含缓存输入，不能直接换算成费用。 |

**实验性流式估算**依赖 Codex Desktop 的本地事件接口。收到兼容的正文增量时，Pulse 使用离线词表估算可见文本的速度。该功能仅通过模拟事件测试，真实客户端兼容性尚未确认。接口不可用时，应用自动使用日志统计。

## 隐私与数据来源

- 读取 `~/.codex/sessions` 和 `~/.codex/archived_sessions` 中的 JSONL 日志。
- 任务运行时，尝试通过本机 Unix 套接字 `~/.codex/ipc/ipc.sock` 订阅对应会话的桌面事件。
- 正文只在内存中处理。应用不上传数据，不需要 API 密钥，也不修改 Codex 的配置、遥测或代理设置。

更多计算细节见[使用说明](使用说明.txt)。

## 从源码构建

需要 Apple Silicon Mac 和 Swift 6 工具链。尚未安装 Xcode Command Line Tools 时可运行 `xcode-select --install`。

```bash
git clone https://github.com/Miical/codex-pulse.git
cd codex-pulse
bash Source/build.sh
open "Codex Pulse.app"
```

验证签名并使用模拟数据运行自检，无需读取个人会话。

```bash
codesign --verify --deep --strict "Codex Pulse.app"
"./Codex Pulse.app/Contents/MacOS/Pulse" --check --synthetic-only
```

去掉 `--synthetic-only` 后，自检还会读取本机日志并在终端输出用量汇总。分享输出前请检查其中的数据。

## 许可与致谢

Codex Pulse 是独立开发的非官方工具，采用 [MIT 许可证](LICENSE)。

测速方法和界面设计参考了 [CodexSpeed](https://github.com/Lmq1111/CodexSpeed)、[CodexTPS](https://github.com/strobil/CodexTPS)、[Codex Token Bar](https://github.com/hututuo/codex-token-bar) 和 [Tokometer](https://github.com/dzeveckij/tokometer)。离线 [o200k_base 词表](https://openaipublic.blob.core.windows.net/encodings/o200k_base.tiktoken) 来自 OpenAI，参见 [tiktoken 许可声明](Source/tiktoken-LICENSE.txt)。
