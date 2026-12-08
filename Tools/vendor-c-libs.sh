#!/usr/bin/env bash
# Vendors the exact C sources Parley needs from upstream release tarballs.
#
# Usage: Tools/vendor-c-libs.sh <opus-src-dir> <speexdsp-src-dir>
#   e.g. opus-1.5.2 (sha256 65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1)
#        speexdsp-1.2.1 (sha256 8c777343e4a6399569c72abc38a95b24db56882c83dbdb6c6424a5f4aeb54d3d)
#
# Opus is built as portable float C (no RTCD / SIMD, no DNN features).
# From speexdsp only the jitter buffer is used.
set -euo pipefail

OPUS_SRC=$(cd "$1" && pwd)
SPEEX_SRC=$(cd "$2" && pwd)
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SOURCES="$ROOT/Packages/ParleyKit/Sources"

# Print the files listed in a Makefile variable (`VAR = \ a.c \ b.c`).
mk_list() { # file var
	awk -v var="$2" '
		$1 == var && $2 == "=" { on = 1; next }
		on { gsub(/\\/, ""); if ($0 ~ /^[[:space:]]*$/) exit; for (i = 1; i <= NF; i++) print $i }
	' "$1"
}

# ---- Opus ------------------------------------------------------------------
OPUS_DST="$SOURCES/COpus"
rm -rf "$OPUS_DST"
mkdir -p "$OPUS_DST/include"

{
	mk_list "$OPUS_SRC/celt_sources.mk" CELT_SOURCES
	mk_list "$OPUS_SRC/silk_sources.mk" SILK_SOURCES
	mk_list "$OPUS_SRC/silk_sources.mk" SILK_SOURCES_FLOAT
	mk_list "$OPUS_SRC/opus_sources.mk" OPUS_SOURCES
	mk_list "$OPUS_SRC/opus_sources.mk" OPUS_SOURCES_FLOAT
} | while read -r f; do
	mkdir -p "$OPUS_DST/$(dirname "$f")"
	cp "$OPUS_SRC/$f" "$OPUS_DST/$f"
done

# Private headers (all top-level headers of each source dir; arch-specific ones are
# only included behind OPUS_ARM_* / OPUS_X86_* defines, which we never set).
for d in celt silk silk/float src; do
	cp "$OPUS_SRC/$d"/*.h "$OPUS_DST/$d/"
done
# Public headers (module interface).
for h in opus.h opus_defines.h opus_types.h opus_multistream.h opus_projection.h opus_custom.h; do
	cp "$OPUS_SRC/include/$h" "$OPUS_DST/include/"
done
cp "$OPUS_SRC/COPYING" "$OPUS_DST/COPYING"

# ---- speexdsp (jitter buffer only) ----------------------------------------
SPEEX_DST="$SOURCES/CSpeexJitter"
rm -rf "$SPEEX_DST"
mkdir -p "$SPEEX_DST/include/speex"
cp "$SPEEX_SRC/libspeexdsp/jitter.c" "$SPEEX_DST/"
cp "$SPEEX_SRC/libspeexdsp/arch.h" "$SPEEX_SRC/libspeexdsp/os_support.h" "$SPEEX_DST/"
cp "$SPEEX_SRC/include/speex/speex_jitter.h" "$SPEEX_SRC/include/speex/speexdsp_types.h" "$SPEEX_DST/include/speex/"
cat > "$SPEEX_DST/include/speex/speexdsp_config_types.h" <<'EOF'
#ifndef __SPEEX_TYPES_H__
#define __SPEEX_TYPES_H__
/* Hand-written replacement for the autoconf-generated header. */
#include <stdint.h>
typedef int16_t spx_int16_t;
typedef uint16_t spx_uint16_t;
typedef int32_t spx_int32_t;
typedef uint32_t spx_uint32_t;
#endif
EOF
cp "$SPEEX_SRC/COPYING" "$SPEEX_DST/COPYING"

echo "Vendored: $(find "$OPUS_DST" -name '*.c' | wc -l | tr -d ' ') opus .c files, speexdsp jitter buffer."
