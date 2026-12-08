#!/usr/bin/env bash
# Regenerates Swift code for the Mumble protocol definitions.
# Requires: protoc, protoc-gen-swift (brew install swift-protobuf).
#
# The .proto files are copied verbatim from upstream mumble (src/Mumble.proto,
# src/MumbleUDP.proto). Generated code is committed so normal builds need no protoc.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PROTOS="$ROOT/Packages/ParleyKit/Protos"
OUT="$ROOT/Packages/ParleyKit/Sources/MumbleProto"

mkdir -p "$OUT"
rm -f "$OUT"/*.pb.swift
protoc \
	--proto_path="$PROTOS" \
	--swift_out="$OUT" \
	--swift_opt=Visibility=Public \
	"$PROTOS/Mumble.proto" "$PROTOS/MumbleUDP.proto"

echo "Generated: $(ls "$OUT")"
