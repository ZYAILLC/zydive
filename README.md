English | [简体中文](README-zh.md)

# ZyDive

ZyDive is an open-source macOS app that looks at your screen and operates
your computer for you: say or type what you want, and it clicks, types and
opens things in your apps, asking you first before anything that sends,
deletes or pays.

**Status:** early development. Nothing is ready to use yet.

## Requirements

- macOS 26 or later on Apple silicon
- Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen) to build

## Build from source

```sh
scripts/bootstrap.sh   # pick a signing identity, generate the Xcode project
scripts/build.sh       # build and sign ZyDive.app
scripts/test.sh        # run all checks and tests
```

`scripts/bootstrap.sh` signs with your Apple Development certificate, so macOS
keeps the app's permissions (Screen Recording, Accessibility, Microphone)
across rebuilds. Without a certificate, run `scripts/bootstrap.sh --self-signed`
to create a local identity that works on your Mac only.

## Acknowledgements

ZyDive builds on Freefall (MIT License). See [NOTICE](NOTICE).
