#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

ORT_VERSION="1.32.0"
ORT_ARCHIVE="onnxruntime-osx-arm64-${ORT_VERSION}.tgz"
ORT_URL="https://github.com/microsoft/onnxruntime/releases/download/v${ORT_VERSION}/${ORT_ARCHIVE}"

MODEL_DIR="Models/phoneticxeus-onnx"
MODEL_URL="https://huggingface.co/allan-valin/phoneticxeus-onnx/resolve/main/model.int8.onnx"
VOCAB_URL="https://huggingface.co/allan-valin/phoneticxeus-onnx/resolve/main/ipa_vocab.json"

mkdir -p Vendor "$MODEL_DIR"

if [[ ! -f "Vendor/onnxruntime/lib/libonnxruntime.1.dylib" ]]; then
    echo "Downloading ONNX Runtime ${ORT_VERSION} (osx-arm64)..."
    curl -fL "$ORT_URL" -o "/tmp/${ORT_ARCHIVE}"
    rm -rf Vendor/onnxruntime "Vendor/onnxruntime-osx-arm64-${ORT_VERSION}"
    tar -xzf "/tmp/${ORT_ARCHIVE}" -C Vendor/
    mv "Vendor/onnxruntime-osx-arm64-${ORT_VERSION}" Vendor/onnxruntime
    rm -f "/tmp/${ORT_ARCHIVE}"
else
    echo "ONNX Runtime already present in Vendor/onnxruntime"
fi

if [[ ! -f "${MODEL_DIR}/model.int8.onnx" ]]; then
    echo "Downloading PhoneticXEUS INT8 ONNX (~582 MB, 4,000+ languages)..."
    curl -fL "$MODEL_URL" -o "${MODEL_DIR}/model.int8.onnx"
else
    echo "PhoneticXEUS model already present in ${MODEL_DIR}"
fi

if [[ ! -f "${MODEL_DIR}/ipa_vocab.json" ]]; then
    curl -fL "$VOCAB_URL" -o "${MODEL_DIR}/ipa_vocab.json"
fi

echo "Setup complete."
