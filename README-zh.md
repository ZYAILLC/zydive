[English](README.md) | 简体中文

# ZyDive

ZyDive 是一个开源的 macOS 应用，能看你的屏幕，替你操作电脑：说出或打出你想做的事，
它就在你的应用里点击、输入、打开东西；发送、删除、付款之前都会先问你。

**状态：** 早期开发中，还不能使用。

## 系统要求

- Apple 芯片的 Mac，macOS 26 或更新版本
- 从源码构建需要 Xcode 26 或更新版本，以及 [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## 从源码构建

```sh
scripts/bootstrap.sh   # 选择签名证书，生成 Xcode 工程
scripts/build.sh       # 构建并签名 ZyDive.app
scripts/test.sh        # 运行全部检查和测试
```

`scripts/bootstrap.sh` 用你的 Apple Development 证书签名，这样重新构建后，
macOS 仍会保留应用的权限（录屏、辅助功能、麦克风）。没有证书时，运行
`scripts/bootstrap.sh --self-signed`，生成一个只在你这台 Mac 上有效的本地证书。

## 致谢

ZyDive 基于 Freefall（MIT 许可证）。详见 [NOTICE](NOTICE)。
