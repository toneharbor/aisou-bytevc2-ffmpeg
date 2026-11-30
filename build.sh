#!/usr/bin/env bash
# 构建自带 bvc2(bytevc2 / H.266 类)解码能力的 ffmpeg / ffprobe。
#
# 用法:
#   ./build.sh                 # 产物落到 dist/
#   BYTEVC2_WORK_DIR=/tmp/w ./build.sh
#
# 产物命名随平台: dist/bytevc2-ffmpeg-<os>-<arch>[.exe] 与同名 -ffprobe。
# 设计与边界见 README.md。
set -euo pipefail

FFMPEG_VERSION="${FFMPEG_VERSION:-8.1.3}"
# 留空则跳过校验并打警告。默认值由 2026-11-30 实测 ffmpeg.org 官方包得出。
FFMPEG_SHA256="${FFMPEG_SHA256:-7138d28c96d9d3e3af4ee3d8cad72741f8ffb40da90c1112235dea3ecd3178a3}"

X264_REPO="https://github.com/mirror/x264.git"
# 分支头不可复现:同一份脚本隔月跑可能拿到不同源码,所以默认钉具体提交。
# 2026-11-30 时 stable 分支头即此值;要升级就改这里,别传分支名。
X264_REF="${X264_REF:-31e19f92f00c7003fa115047ce50978bc98c3a0d}"

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK_DIR="${BYTEVC2_WORK_DIR:-$HERE/build}"
OUT_DIR="${BYTEVC2_OUT_DIR:-$HERE/dist}"

# MSYS 下原生程序(clang / pkg-config / install)只认盘符形式(C:/...),
# sh 脚本与 msys 程序(patch / cp / tar)只认 /c/... 形式;cygpath 是唯一可靠的
# 转换器,非 MSYS 平台上恒等返回。
to_native() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

detect_os() {
  case "$(uname -s)" in
    Darwin) printf 'darwin' ;;
    Linux) printf 'linux' ;;
    MINGW*|MSYS*|CYGWIN*) printf 'win' ;;
    *) echo "错误:不支持的主机平台 $(uname -s)。" >&2; exit 1 ;;
  esac
}

detect_arch() {
  case "$(uname -m)" in
    arm64|aarch64) printf 'arm64' ;;
    x86_64|amd64) printf 'x64' ;;
    *) echo "错误:不支持的 CPU 架构 $(uname -m)。" >&2; exit 1 ;;
  esac
}

OS="$(detect_os)"
ARCH="$(detect_arch)"
SUFFIX=""
[ "$OS" = "win" ] && SUFFIX=".exe"

# macOS 没有 nproc,只有 sysctl;Linux/MSYS 反之。原脚本在 macOS 上 $(nproc)
# 展开为空,`make -j` 退化成不限并发,这里统一兜住。
JOBS="$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)"

mkdir -p "$WORK_DIR" "$OUT_DIR"
cd "$WORK_DIR"

TARBALL="ffmpeg-$FFMPEG_VERSION.tar.xz"
if [ ! -d "ffmpeg-$FFMPEG_VERSION" ]; then
  if [ ! -f "$TARBALL" ]; then
    echo "==> 下载 ffmpeg $FFMPEG_VERSION 源码..."
    curl -fsSL -o "$TARBALL" "https://ffmpeg.org/releases/$TARBALL"
  fi
  if [ -n "$FFMPEG_SHA256" ]; then
    # macOS 只有 shasum,Linux 只有 sha256sum,两者输出格式一致(前 32 字节即摘要)。
    if command -v sha256sum >/dev/null 2>&1; then
      actual="$(sha256sum "$TARBALL" | cut -d' ' -f1)"
    else
      actual="$(shasum -a 256 "$TARBALL" | cut -d' ' -f1)"
    fi
    if [ "$actual" != "$FFMPEG_SHA256" ]; then
      echo "错误:ffmpeg 源码校验失败(期望 $FFMPEG_SHA256,实际 $actual)。" >&2
      exit 1
    fi
  else
    echo "警告:未设置 FFMPEG_SHA256,跳过源码校验。" >&2
  fi
  tar -xf "$TARBALL"
fi

FFMPEG_SRC="$WORK_DIR/ffmpeg-$FFMPEG_VERSION"
cd "$FFMPEG_SRC"

if ! grep -q bvc2 libavcodec/allcodecs.c; then
  echo "==> 打 BVC2 解码补丁..."
  PATCH_FILE="$(to_native "$HERE/0001-add-bvc2-decoder.patch")"
  # 只用 patch,不用 git apply。实测:当外层目录是 git 仓库且 build/ 命中
  # .gitignore 时,git apply 会对补丁里每个文件打印 `Skipped patch` 却返回 0,
  # 树完全没改 —— 静默失败。patch 不读 git 规则,没有这个问题。
  if patch -p1 -l --dry-run -i "$PATCH_FILE" >/dev/null 2>&1; then
    patch -p1 -l --no-backup-if-mismatch -i "$PATCH_FILE" >/dev/null
  else
    echo "错误:BVC2 补丁与当前 ffmpeg 源码不匹配($PATCH_FILE)。" >&2
    exit 1
  fi
  # configure 不校验解码器名,补丁没打上时 --enable-decoder=bvc2 也不报错,
  # 产物要到运行期才露馅,所以必须验结果。
  if ! grep -q bvc2 libavcodec/allcodecs.c; then
    echo "错误:BVC2 补丁未生效($PATCH_FILE)。" >&2
    exit 1
  fi
fi

X264_DIR="$WORK_DIR/x264"
X264_PREFIX="$WORK_DIR/x264-prefix"
EXTRA_CONFIGURE_ARGS=()
X264_ARGS=(--enable-static --disable-cli --enable-pic --disable-opencl --prefix="$X264_PREFIX")
# x86 手写汇编要 nasm;缺了就退回纯 C,汇编器缺席不该让构建失败。
# 这段放在 x264 缓存判断之外,保证「复用缓存」与「重新编译」两条路径下
# ffmpeg 的 configure 参数完全一致。
if [ "$ARCH" = "x64" ] && ! command -v nasm >/dev/null 2>&1; then
  X264_ARGS+=(--disable-asm)
  EXTRA_CONFIGURE_ARGS+=(--disable-x86asm)
fi

if [ ! -f "$X264_PREFIX/lib/libx264.a" ]; then
  echo "==> 编译 x264($X264_REF)..."
  # 不用 clone:按 sha 拉取时整树历史是纯浪费,init + fetch --depth 1 + FETCH_HEAD
  # 对「分支名」和「具体提交」两种 ref 走同一套流程。
  if [ ! -d "$X264_DIR/.git" ]; then
    mkdir -p "$X264_DIR"
    git -C "$X264_DIR" init -q
    git -C "$X264_DIR" remote add origin "$X264_REPO"
  fi
  if ! git -C "$X264_DIR" fetch -q --depth 1 origin "$X264_REF"; then
    echo "错误:x264 拉取 $X264_REF 失败(按 sha 拉取需服务端支持,或网络不可达)。" >&2
    exit 1
  fi
  git -C "$X264_DIR" checkout -q --force FETCH_HEAD
  rm -f "$X264_DIR/config.mak" "$X264_DIR/config.h" "$X264_DIR/.depend"

  ( cd "$X264_DIR" && ./configure "${X264_ARGS[@]}" && make -j"$JOBS" && make install )
fi

export PKG_CONFIG_PATH="$X264_PREFIX/lib/pkgconfig"

CONFIGURE_ARGS=(
  --extra-version=bvc2
  --disable-everything --disable-doc --disable-debug --disable-network
  # 必须关 autodetect:它会自动打开 libxcb/xlib/vulkan 等,把这些库的
  # 绝对路径写进 EXTRALIBS。实测 macOS 产物因此动态依赖
  # /usr/local/opt/libx11/lib/libX11.6.dylib 等 Homebrew 库,拷到用户机器
  # 直接 dyld 报错。要发的是单文件,任何自动探测到的外部库都是风险。
  --disable-autodetect
  --enable-gpl --enable-version3 --disable-shared --enable-static
  --pkg-config-flags=--static
  --enable-decoder=bvc2,vvc,h264,hevc,aac --enable-parser=h264,aac
  --enable-encoder=aac,libx264 --enable-demuxer=mov --enable-muxer=mp4
  --enable-protocol=file,crypto,pipe --enable-bsf=h264_mp4toannexb,aac_adtstoasc
  --enable-filter=scale,format,aresample,null
  --enable-swscale --enable-swresample --enable-avfilter
  --enable-libx264
  --extra-cflags="-I$X264_PREFIX/include"
)
# Windows 上 mingw 默认动态链接 libgcc / libwinpthread,产物拷到别的机器就报
# 「找不到 libgcc_s_seh-1.dll」。要发的是单文件,必须显式全静态。
LDFLAGS_EXTRA="-L$X264_PREFIX/lib"
if [ "$OS" = "win" ]; then
  LDFLAGS_EXTRA="$LDFLAGS_EXTRA -static -static-libgcc"
fi
CONFIGURE_ARGS+=(--extra-ldflags="$LDFLAGS_EXTRA")
CONFIGURE_ARGS+=(${EXTRA_CONFIGURE_ARGS[@]+"${EXTRA_CONFIGURE_ARGS[@]}"})

echo "==> 配置 ffmpeg($OS-$ARCH)..."
./configure "${CONFIGURE_ARGS[@]}"

# configure 通过就代表补丁、组件名、x264 链接全部成立;真正的编译留给 CI。
# 本地只想确认脚本没写错时用它,省掉几十分钟。
if [ "${BYTEVC2_CONFIGURE_ONLY:-0}" = "1" ]; then
  echo "==> BYTEVC2_CONFIGURE_ONLY=1,configure 通过,跳过编译。"
  exit 0
fi

make -j"$JOBS"

for bin in ffmpeg ffprobe; do
  target="$OUT_DIR/bytevc2-$bin-$OS-$ARCH$SUFFIX"
  cp -f "$bin$SUFFIX" "$target"
  echo "==> $target"
done
ls -l "$OUT_DIR"