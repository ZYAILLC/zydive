[English](README.md) | 简体中文

# ChatGPT 订阅小样（`chatgpt-spike`）

一个小型命令行工具，用来验证 ZyDive 能否通过面向开源应用的 **Sign in with ChatGPT**
直接使用 ChatGPT 订阅（中间不经过 Codex），以及模型针对一张 1280 像素宽的截图
回复一行 ZyDive 命令有多快。

截图是用 CoreGraphics 在屏幕外绘制的模拟应用窗口
（`chatgpt-spike layout --out window.jpg` 会把它写出来）。不会截取或发送真实屏幕。

## 构建

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun --sdk macosx swift build -c release
xcrun --sdk macosx swift test          # SSE 解析器和命令识别
```

需要 macOS 26 及以上和 Apple 芯片。没有第三方依赖。

## 用本地模拟服务器测试

```sh
./mock-test.sh
```

脚本会在 127.0.0.1 上启动 `MockServer/mock_server.py`（只用 Python 3 标准库），
然后对它依次运行 login → models → bench → probe-params → refresh → logout 并检查结果。
浏览器这一步由 `MockServer/fake-browser.sh` 代替：它请求授权地址，再跟随重定向回到
本机回调地址。测试使用自己的钥匙串服务名，退出时删除它创建的所有条目。

模拟服务器覆盖：动态注册和重新授权、PKCE、`state`、`iss`、下发的 `client_id`、
ID 令牌检查（签名、签发方、受众、过期时间、nonce）、缺少 `chatgpt.tokens.use.direct`
权限范围、轮换的刷新令牌（同一进程内和跨进程都只刷新一次）、`invalid_grant`、
`earliest_refresh_at`、吊销、模型列表，以及流式响应：拆成 1–9 字节的分块、
LF 或 CRLF 换行、多行 `data:` 字段、被拆开的 UTF-8 字符、用量上限错误
（HTTP 429 和流中途的 `response.failed`）以及被截断的流。

## 真实登录和基准测试

只有账号本人能在自己的浏览器里完成这一步。每次基准测试都会消耗订阅用量
（两个模型大约 20 次请求，另加 13 次小的探测请求）。

```sh
B=.build/release/chatgpt-spike
$B login                      # 打开浏览器：Continue with ChatGPT
$B status                     # 从不打印令牌
$B models                     # 从这个列表里选两个 slug
$B probe-params --model SLUG1 # reasoning.effort / 图片 detail / service_tier 是否被接受？
$B bench --model SLUG1 --runs 10
$B bench --model SLUG2 --runs 10
$B bench --model SLUG1 --runs 10 --effort low --detail low   # 仅当探测显示这些参数被接受时
$B refresh --force            # 在 earliest_refresh_at 之后（status 会显示）
$B logout                     # 可选：吊销会话，保留 client_id 和 host id
```

结果（耗时、模型回复、被接受或拒绝的参数；从不包含令牌）以 JSON 写入
`~/Library/Application Support/zydive-dev/spikes/`。

`probe-authorize` 向真实的授权地址发送一次未认证的请求，只报告 HTTP 状态码以及
重定向的主机和路径。

## 说明

- 令牌只保存在登录钥匙串里（通用密码，不同步，服务名 `ai.zydive.dev.spike.chatgpt`），
  从不打印，也不写入文件。`reset` 会删除这些条目。
- 重新构建后，macOS 可能会询问一次是否允许新的可执行文件读取该钥匙串条目。
- 输出默认是英文；加 `--lang zh` 显示简体中文。
- `--issuer` 和 `--api-base` 让工具连接另一台服务器（例如模拟服务器）。
