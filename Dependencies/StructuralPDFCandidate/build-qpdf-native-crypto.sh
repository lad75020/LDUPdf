#!/bin/bash
# Build the pinned qpdf release as a static library with ONLY its built-in
# crypto provider (no OpenSSL/GnuTLS), for the sandboxed worker. Nothing is
# installed on the host; all output stays in the owned candidate directory.
set -euo pipefail
ROOT=/Volumes/WDBlack4TB/Code/LDUPdf/.hermes/dependency-candidates/qpdf-12.4.2-native-crypto
URL=https://github.com/qpdf/qpdf/releases/download/v12.4.2/qpdf-12.4.2.tar.gz
EXPECTED=8a58af5b6141319287c1883bec8bd1bd545b7567b7fc5e6ce5d25a1c85f36397
mkdir "$ROOT"
cd "$ROOT"
curl --fail --location --silent --show-error --proto '=https' --tlsv1.2 -o qpdf.tar.gz "$URL"
ACTUAL=$(shasum -a 256 qpdf.tar.gz | cut -d' ' -f1)
if [ "$ACTUAL" != "$EXPECTED" ]; then echo "SHA mismatch: $ACTUAL"; exit 3; fi
mkdir src && tar -xzf qpdf.tar.gz -C src --strip-components=1
cmake -S src -B build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
  -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=27.0 \
  -DREQUIRE_CRYPTO_NATIVE=ON -DREQUIRE_CRYPTO_OPENSSL=OFF -DREQUIRE_CRYPTO_GNUTLS=OFF \
  -DUSE_IMPLICIT_CRYPTO=OFF -DBUILD_DOC=OFF -DINSTALL_EXAMPLES=OFF \
  -DCMAKE_FIND_FRAMEWORK=NEVER \
  `# KNOWN LIMIT: qpdf's CMake ignored JPEG_INCLUDE_DIR/JPEG_LIBRARY and used the` \
  `# Homebrew jpeg-turbo headers on the include path. The recorded build used` \
  `# jpeg-turbo 3.2.0 headers, matching the vendored libjpeg.a. Verify that version` \
  `# (readlink -f /opt/homebrew/include/jpeglib.h) before reusing this script.` \
  > configure.log 2>&1 || { tail -40 configure.log; exit 4; }
grep -i -E 'crypto|jpeg|zlib' configure.log | head -20 || true
ninja -C build -t targets all 2>/dev/null | grep -E '^libqpdf[^/]*: ' | head || true
cmake --build build --target libqpdf_static > build.log 2>&1 || cmake --build build --target libqpdf >> build.log 2>&1 || { tail -40 build.log; exit 5; }
find build -name 'libqpdf*.a' -exec ls -l {} \; -exec shasum -a 256 {} \;
echo BUILD-DONE
