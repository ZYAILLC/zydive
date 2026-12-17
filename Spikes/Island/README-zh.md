[English](README.md) | 简体中文

# 悬浮岛小样

一个小型 AppKit + SwiftUI 后台应用，用来验证 ZyDive 的悬浮岛：刘海屏和普通屏、
全屏应用、多个桌面空间、显示器变化、焦点、鼠标穿透、减弱动态效果，以及截屏时排除悬浮岛。

需要 macOS 26 及以上、Apple 芯片和 Xcode。

## 构建

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./bundle.sh            # 生成 build/IslandSpike.app
```

`bundle.sh` 优先用 `ISLAND_SIGN_IDENTITY` 指定的证书签名，否则用钥匙串里第一个
“Apple Development”证书，都没有时用临时签名。证书固定后，重新构建不会让录屏权限失效。

## 运行

```sh
APP=build/IslandSpike.app/Contents/MacOS/IslandSpike
$APP                      # 显示在鼠标所在的屏幕，英文
$APP --lang zh            # 简体中文
$APP --cycle 2            # 每 2 秒切换：空闲 → 正在听 → 操作中 → 等你确认
$APP --reduce-motion on   # 强制减弱动态效果（默认跟随系统设置）
$APP --send confirm       # 在另一个终端发送命令：idle|input|listening|acting|confirm|next|focus-field|collapse|dump|quit
```

在悬浮岛上操作：点空闲的岛打开输入框，点麦克风进入“正在听”，点识别文字开始演示任务
（2.4 秒后进入确认），点“停止”“不发送”“发送”回到空闲。只有点输入框时悬浮岛才接收键盘；
按 Esc 或离开输入状态后把键盘还回去。

命令通过分布式通知传递，不需要全局事件监听，也不需要“输入监控”权限。

## 检查

```sh
$APP --selftest               # 用虚拟显示器检查位置和点击区域的计算
$APP --probe [--synthetic]    # JSON：每块屏幕、刘海位置、面板和悬浮岛的位置
$APP --render out/render      # 离屏渲染每个状态的 PNG，中英文、刘海和胶囊两种
./verify.py [--fullscreen]    # 启动应用，只通过窗口元数据检查
$APP --capture-test           # 截屏排除（需要录屏权限）
```

- `verify.py` 只读窗口位置、层级和最前面的应用，不截屏。`--fullscreen` 会打开一个全屏窗口，持续约 5 秒。
- `--capture-test` 在悬浮岛里画一个品红色标记，只截取悬浮岛所在的矩形，分别在排除和不排除时统计标记像素数。
  不保存任何图片。没有录屏权限时输出“not permitted”并以代码 3 退出，不会弹出授权请求。

## 布局规则

- 有刘海：贴住屏幕顶部，高度等于刘海高度，宽度取 `max(刘海宽度 + 2 × 50, 设计宽度)`；顶部一行在刘海位置留空。
- 没有刘海：离菜单栏 12 点的胶囊（菜单栏隐藏时离顶部 12 点），圆角 22，空闲时宽 360。
- 面板是固定大小、透明、不激活应用的 `NSPanel`，层级比状态栏图标高一级。只有鼠标在悬浮岛形状上时才接收鼠标。
