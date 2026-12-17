[English](README.md) | 简体中文

# agy MCP 小样：agy + ZyDive MCP 工具

验证通过 Google Antigravity CLI（`agy`）运行 ZyDive 任务的三件事：

1. `agy` 背后的模型能否看到以 MCP `image` 内容返回的截图？
2. 能否把权限限制为只允许 ZyDive 工具？
3. 用户自己的 `agy` 设置是否保持不变？

这里不会截取真实屏幕，也不会点击任何东西。“屏幕”是用 CoreGraphics 在屏幕外绘制的
模拟图片，点击只做记录。

## 内容

| 文件 | 说明 |
|---|---|
| `Sources/mcp-spike/` | 基于 stdio 的最小 MCP 服务（按行分隔的 JSON-RPC，不用 SDK）。工具：`zydive_look`、`zydive_click`。 |
| `test_client.py` | 只用标准库的 MCP 客户端测试：握手、工具、PNG 检查、错误、取消、钥匙串令牌、延迟。 |
| `prepare-agy.sh` | 创建隔离的 agy 工作区和一次性令牌。 |
| `run-agy.sh` | 以无界面方式对测试任务运行 `agy`，并写出 `agy-result.json`。 |
| `agy_driver.py` | 启动和停止 `agy`，记录 stream-json 事件，分析这次运行。 |
| `tests/selftest.sh`、`tests/fake_agy.py` | 用假的 `agy`（测试替身，不是 agy）测试脚本逻辑。 |

## MCP 服务

协议支持：

- **2026-07-28（当前版本）：** 没有握手。每个请求都带
  `_meta["io.modelcontextprotocol/protocolVersion"]` 和 `clientCapabilities`。
  支持 `server/discover`、`resultType`、`ttlMs`/`cacheScope`，未知版本返回错误 `-32022`。
- **2025-11-25、2025-06-18、2025-03-26、2024-11-05：** `initialize` 握手并协商版本，然后支持 `ping`。
- 两者都支持：`tools/list`、`tools/call`、`notifications/cancelled`（被取消的调用不会得到响应），
  以及标准 JSON-RPC 错误（`-32700`、`-32600`、`-32601`、`-32602`）。

工具：

- `zydive_look`：以 `image` 内容块返回一张 1280x800 的 PNG，另加一个包含元素表的文本块。
  PNG 上显示一个随机的 6 字符验证码。元素表里不包含这个验证码，所以模型只有看到图片才能报出它。
  验证码写入 `results.jsonl`。
- `zydive_click {target: "#N" | "x,y"}`：把目标对应到模拟屏幕上并记录下来。

日志写到 `$ZYDIVE_SPIKE_RUN_DIR`（默认 `~/Library/Application Support/zydive-dev/mcp-spike-runs/…`）：
`calls.jsonl`（每条消息及时间戳和延迟）、`results.jsonl`（验证码和点击）以及
`screen-state.json`。图片内容和令牌从不写入日志。

**令牌。** `ZYDIVE_TOKEN` 存的是钥匙串引用（`kc:<uuid>`），不是密钥本身。密钥只由 `mcp-spike`
创建和读取（`token-create`、`token-check`、`token-delete`）。`run-agy.sh` 在运行结束时删除它。
没有有效令牌时，`tools/call` 返回工具错误。`ZYDIVE_SPIKE_ALLOW_NO_TOKEN=1` 可以关闭这项检查，
但只在没有设置 `ZYDIVE_TOKEN` 时生效。测试会用到它。
令牌使用钥匙串服务名 `ai.zydive.spike.agy-session`。`ZYDIVE_SPIKE_KEYCHAIN_SUFFIX` 会给它加一个后缀；
测试为每次运行设置不同的后缀，这样同时运行的测试不会看到彼此的令牌。

## 运行

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun --sdk macosx swift build -c release          # 预期没有警告
/usr/bin/python3 -I test_client.py                 # MCP 服务测试 + 延迟
bash tests/selftest.sh                             # 用假的 agy 测试脚本
./run-agy.sh --hash-only                           # 只输出两个 agy 文件的 SHA-256
```

真实运行需要已安装并登录的 `agy`。请自己安装和登录；脚本从不做这两件事：

```bash
./run-agy.sh                                       # 没有 agy 时退出码为 3，未登录时为 4
AGY_AGENT_VARIANT=named-tools ./run-agy.sh         # 代理明确列出两个 MCP 工具
AGY_AGENT_VARIANT=defaults ./run-agy.sh            # 不设 excludeDefaultComponents（只靠权限规则）
AGY_TRUST_VIA_SETTINGS=1 ./run-agy.sh              # 只在本次会话中把工作区加入 trustedWorkspaces
AGY_MODEL=<slug> ./run-agy.sh                      # 见 `agy models`
```

`run-agy.sh` 依次做这些事：

1. 查找 `agy`（`$AGY_PATH`、`~/.local/bin`、`/opt/homebrew/bin`、`/usr/local/bin`，然后是登录 shell 的
   `PATH`），并检查 `agy login --status`。
2. 运行 `prepare-agy.sh`。它在 `~/Library/Application Support/zydive-dev/agy-workspace/` 下写出
   `.agents/mcp_config.json`（服务 `zydive-<随机>`、立即注册的工具、`enabledTools`）和
   `.agents/agents/zydive.md`（`excludeDefaultComponents: true`）。
3. 计算 `~/.gemini/antigravity-cli/settings.json` 和 `~/.gemini/config/mcp_config.json` 的哈希。
   这两个文件是它在 `~/.gemini` 下唯一接触的东西，而且只为计算哈希而读取。
4. 运行 `agy --agent zydive --input-format stream-json --output-format stream-json --print-timeout 10m
   --settings '<json>'`。设置：允许 `mcp(zydive-<随机>/*)`；拒绝 `command(*)`、`read_file(*)`、
   `write_file(*)`、`read_url(*)`、`execute_url(*)`；`agentMode: ""`。任务作为一个 `user` 事件从标准输入发送。
   文档说明在 stream-json 输入模式下 `-p` 提示会被丢弃，所以不使用 `-p`。
   从不使用 `--dangerously-skip-permissions`。
5. 收到第一个 `result` 事件后关闭标准输入。超时或按 Ctrl-C 时，它只停止自己启动的 `agy` 子进程：
   先发 SIGINT，2 秒后发 SIGTERM，再过 2 秒发 SIGKILL。
6. 再次计算两个文件的哈希，报告并结束这次运行残留的服务进程，然后删除令牌。
7. 写出 `agy-runs/<run-id>/agy-result.json`。其中记录回答里是否包含生成的验证码（`image_seen`）、
   点击、每一步的耗时、被暴露、被尝试和被执行的工具、stderr 里的权限提示，以及设置文件是否保持不变。

消息默认是英文。设置 `ZYDIVE_LANG=zh-Hans` 显示简体中文。
