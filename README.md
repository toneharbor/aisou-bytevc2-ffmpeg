# aisou-bytevc2-ffmpeg

把 `bytevc2`（字节 bvc2 / H.266 类）档位转成通用 H.264 的 ffmpeg 预编译二进制。

本仓库只做一件事：**GitHub Actions 按平台构建、Release 发布**。调用方按平台
下载对应资产即可，不需要本地装工具链。

## 为什么需要

`bytevc2` 的码流本身是标准 VVC，**私有的是容器外壳**：轨道四字码 `bvc2`、
配置盒 `bv2C`（不是 `vvcC`）、盒内 NAL 按 4 字节长度前缀打包。常见
ffmpeg / 浏览器 / AOSP 都不认这套外壳，所以这一档在客户端表现为
`readyState=4` 但 `videoWidth=0`、无报错、画面静止。

补丁来源 [`wxyzh/ffmpeg-bvc2`](https://github.com/wxyzh/ffmpeg-bvc2)（从
librempeg 移植），做三件事：`isom` 里把 `bvc2` 四字码映射到
`AV_CODEC_ID_BVC2`、按 4 字节长度前缀切 NAL、整体复用 VVC 解码器。

实测外壳与码流必须成对出现，缺一不可：

| 轨道四字码 + 配置盒 | 原版 ffmpeg | 打补丁后 |
| --- | --- | --- |
| `vvc1` + `vvcC` | 能解 | 能解 |
| `bvc2` + `vvcC` | 不认 | `Invalid NAL unit size` |
| `vvc1` + `bv2C` | 不认 | 不认 |
| `bvc2` + `bv2C` | 不认 | **能解** |

## 产物

| 平台 | 资产名 |
| --- | --- |
| macOS Apple Silicon | `bytevc2-ffmpeg-darwin-arm64` |
| macOS Intel | `bytevc2-ffmpeg-darwin-x64` |
| Linux x86_64 | `bytevc2-ffmpeg-linux-x64` |
| Linux arm64 | `bytevc2-ffmpeg-linux-arm64` |
| Windows x64 | `bytevc2-ffmpeg-win-x64.exe` |

每个平台同时发布同名 `bytevc2-ffprobe-*`，以及 `SHA256SUMS`。

## 用法

输入是**已落到本地磁盘**的文件（见「已知边界」的不带 TLS）：

```sh
bytevc2-ffmpeg -decryption_key <key_hex> -i encrypted.mp4 \
  -map 0:v:0 -map 0:a:0? \
  -c:v libx264 -preset ultrafast -crf 25 -pix_fmt yuv420p \
  -c:a aac -movflags +faststart -y plain_h264.mp4
```

明文输入直接去掉 `-decryption_key`。

`-pix_fmt yuv420p` 不要省：VVC 常见 10bit / 422，Safari 只吃 420 8bit。

## 本地构建

依赖：`curl`、`tar`、`make`、`git`、`pkg-config`、C 工具链；x86 另需 `nasm`
（缺了会自动退回纯 C，但慢）。

```sh
./build.sh
# 产物: dist/bytevc2-ffmpeg-<os>-<arch>[.exe] + 同名 -ffprobe
```

可覆盖的变量：

| 变量 | 作用 |
| --- | --- |
| `BYTEVC2_WORK_DIR` | 源码树与目标文件目录（默认 `build/`） |
| `BYTEVC2_OUT_DIR` | 产物目录（默认 `dist/`） |
| `FFMPEG_SHA256` | 非空则校验源码包；留空只打警告 |
| `X264_REF` | x264 检出引用（默认 `stable`，建议 CI 钉具体 commit） |

## CI

推 `v*` tag 触发 `.github/workflows/release.yml`：5 平台并行构建 → 校验
`-version` 带 `bvc2`、`-decoders` 有 `bvc2`、`-encoders` 有 `libx264` →
上传产物 → 汇总生成 `SHA256SUMS` → 建 Release。

`macos-15` 是 arm64 镜像、`macos-15-intel` 是 Intel 镜像（`macos-14` 与 `macos-13`
已下线，别再写）。若某个 label 不可用，改 `macos-26` / `macos-26-intel`。

## 已知边界

- **不带 TLS**：`--disable-network`，协议只开 `file,crypto,pipe`，不能直拉
  `https` 远端地址。调用方要么先落盘，要么自己起代理。
- **软件编码**：x264 ultrafast。720p 一集约几秒；1080p 137s 一集实测约 18s。
- **静态链接**：产物是自包含静态二进制，不依赖系统 ffmpeg / libx264。

## 许可

ffmpeg、本补丁、libx264 均为 GPL（补丁以 `--enable-gpl --enable-version3`
构建，x264 是 GPL-2.0+）。因此本仓库及其二进制产物按 **GPL-3.0** 分发；
再分发二进制时须附上本仓库源码与构建脚本（即本仓库本身）。