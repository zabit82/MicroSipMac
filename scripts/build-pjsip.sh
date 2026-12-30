#!/usr/bin/env bash
set -euo pipefail

PJ_VERSION="2.15.1"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CACHE_DIR="${ROOT_DIR}/.build-cache"
SRC_DIR="${CACHE_DIR}/pjproject-${PJ_VERSION}"
TARBALL="${CACHE_DIR}/pjproject-${PJ_VERSION}.tar.gz"
PREFIX_DIR="${ROOT_DIR}/vendor/pjsip"

if ! command -v brew >/dev/null 2>&1; then
  echo "ERROR: Homebrew is required. Install it from https://brew.sh" >&2
  exit 1
fi

OPENSSL_PREFIX="$(brew --prefix openssl@3 2>/dev/null || true)"
OPUS_PREFIX="$(brew --prefix opus 2>/dev/null || true)"

if [ -z "${OPENSSL_PREFIX}" ] || [ ! -d "${OPENSSL_PREFIX}" ]; then
  echo "ERROR: openssl@3 not found. Install it with: brew install openssl@3" >&2
  exit 1
fi

if [ -z "${OPUS_PREFIX}" ] || [ ! -d "${OPUS_PREFIX}" ]; then
  echo "ERROR: opus not found. Install it with: brew install opus" >&2
  exit 1
fi

mkdir -p "${CACHE_DIR}" "${PREFIX_DIR}"

if [ ! -f "${TARBALL}" ]; then
  echo "Downloading pjproject ${PJ_VERSION}..."
  curl -fSL -o "${TARBALL}" "https://github.com/pjsip/pjproject/archive/refs/tags/${PJ_VERSION}.tar.gz"
fi

if [ ! -d "${SRC_DIR}" ]; then
  echo "Extracting pjproject ${PJ_VERSION}..."
  tar -xzf "${TARBALL}" -C "${CACHE_DIR}"
fi

cat > "${SRC_DIR}/pjlib/include/pj/config_site.h" <<'EOF'
#define PJMEDIA_HAS_VIDEO 0
#define PJ_HAS_IPV6 0
#define PJ_HAS_SSL_SOCK 1
#define PJMEDIA_HAS_SRTP 1
#define PJMEDIA_SRTP_HAS_DTLS 1
#define PJMEDIA_HAS_OPUS_CODEC 1
#define PJMEDIA_AUDIO_DEV_HAS_COREAUDIO 1
#define PJSUA_MAX_CALLS 8
#define PJSUA_MAX_ACC 4
#define PJSIP_MAX_PKT_LEN 8192
#define PJ_LOG_MAX_SIZE 8192
#define PJMEDIA_CONF_USE_SWITCH_BOARD 0
EOF

cd "${SRC_DIR}"

export CFLAGS="-arch arm64 -mmacosx-version-min=15.0 -O2 -I${OPENSSL_PREFIX}/include -I${OPUS_PREFIX}/include"
export CXXFLAGS="${CFLAGS}"
export LDFLAGS="-arch arm64 -mmacosx-version-min=15.0 -L${OPENSSL_PREFIX}/lib -L${OPUS_PREFIX}/lib"

echo "Configuring pjproject ${PJ_VERSION} for arm64 macOS..."
./configure \
  --prefix="${PREFIX_DIR}" \
  --with-ssl="${OPENSSL_PREFIX}" \
  --with-opus="${OPUS_PREFIX}" \
  --disable-video \
  --disable-ffmpeg \
  --disable-sdl \
  --disable-v4l2 \
  --disable-libwebrtc \
  --disable-opencore-amr \
  --disable-silk \
  --disable-bcg729 \
  --disable-g7221-codec \
  --disable-speex-aec \
  --disable-pjsua2 \
  --enable-epoll=no

echo "Building pjproject ${PJ_VERSION}..."
make dep
make lib
make install

echo "Normalizing static archive names in ${PREFIX_DIR}/lib..."
mkdir -p "${PREFIX_DIR}/lib/normalized"
rm -f "${PREFIX_DIR}/lib/normalized/"*.a

for lib in "${PREFIX_DIR}/lib/"lib*.a; do
  base="$(basename "${lib}")"
  # Strip target triple suffix: libpjsua-arm-apple-darwin27.3.0.a -> libpjsua.a
  normalized="$(echo "${base}" | sed -E 's/-(aarch64|arm64|arm)-apple-darwin.*\.a$/.a/')"
  ln -sf "../${base}" "${PREFIX_DIR}/lib/normalized/${normalized}"
done

# Generate deterministic xcconfig listing all normalized PJSIP static libs
LIB_FLAGS=""
for lib in \
  libpjsua.a \
  libpjsip-ua.a \
  libpjsip-simple.a \
  libpjsip.a \
  libpjmedia-codec.a \
  libpjmedia-audiodev.a \
  libpjmedia-videodev.a \
  libpjmedia.a \
  libpjsdp.a \
  libpjnath.a \
  libpjlib-util.a \
  libsrtp.a \
  libresample.a \
  libgsmcodec.a \
  libspeex.a \
  libilbccodec.a \
  libpj.a
do
  if [ -f "${PREFIX_DIR}/lib/normalized/${lib}" ]; then
    LIB_FLAGS="${LIB_FLAGS} \$(SRCROOT)/vendor/pjsip/lib/normalized/${lib}"
  fi
done

cat > "${PREFIX_DIR}/pjsip.xcconfig" <<EOF
PJSIP_HEADER_SEARCH_PATHS = \$(SRCROOT)/vendor/pjsip/include ${OPENSSL_PREFIX}/include ${OPUS_PREFIX}/include
PJSIP_OTHER_LDFLAGS = ${LIB_FLAGS} ${OPENSSL_PREFIX}/lib/libssl.a ${OPENSSL_PREFIX}/lib/libcrypto.a ${OPUS_PREFIX}/lib/libopus.a
PJSIP_OTHER_CFLAGS = -DPJ_AUTOCONF=1 -DPJ_IS_BIG_ENDIAN=0 -DPJ_IS_LITTLE_ENDIAN=1
EOF

echo "Done! Installed PJSIP ${PJ_VERSION} to ${PREFIX_DIR}"
ls -la "${PREFIX_DIR}/lib/normalized"
