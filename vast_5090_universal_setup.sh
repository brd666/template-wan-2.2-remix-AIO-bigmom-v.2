#!/bin/bash
# Universal RTX 5090 (32GB) Provisioning Script for Vast.ai
# Image: vastai/comfy:v0.44.0-cuda-13.2-py312 (ComfyUI pinned to v0.44.2)
# Filters on Vast.ai: RTX 5090, CUDA >= 13.2, RAM >= 80 GB, Disk >= 180 GB, inet_down_cost <= 0.003 $/GB
# Env vars:
#   MODE=h3      (h3 | wan | both; default=h3)
#   CIVITAI_TOKEN=...  (optional, for Abliterated Qwen3-VL 4B)
set -o pipefail
export PIP_NO_CACHE_DIR=1
export DEBIAN_FRONTEND=noninteractive

MODE="${MODE:-h3}"
PY_EXEC="/venv/main/bin/python"
PIP_EXEC="/venv/main/bin/python -m pip"
COMFY_DIR="/workspace/ComfyUI"
NODES_DIR="$COMFY_DIR/custom_nodes"
MODELS_DIR="$COMFY_DIR/models"

echo "=== Preflight GPU check ==="
nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv || exit 1
$PY_EXEC -c 'import ctypes, sys; sys.exit(0 if ctypes.CDLL("libcuda.so.1").cuInit(0)==0 else 1)' || { echo "Dead GPU!"; exit 1; }

apt-get update -qq && apt-get install -y -qq ffmpeg aria2 libgl1 libglx-mesa0 wget git curl >/dev/null
mkdir -p /opt/da
$PIP_EXEC freeze 2>/dev/null | grep -i -E '^(torch|torchvision|torchaudio)==' > /opt/da/constraints.txt

# Ensure ComfyUI core v0.44.2
if [ ! -d "$COMFY_DIR/.git" ] && [ -d "/opt/workspace-internal/ComfyUI" ]; then
    cp -rn /opt/workspace-internal/ComfyUI/. "$COMFY_DIR/"
fi
(cd "$COMFY_DIR" && git fetch --tags --force origin >/dev/null 2>&1 || true)
(cd "$COMFY_DIR" && git checkout --force v0.44.2)
(cd "$COMFY_DIR" && $PIP_EXEC install -q -c /opt/da/constraints.txt -r requirements.txt)
$PIP_EXEC install -q -c /opt/da/constraints.txt opencv-python-headless accelerate dynamicprompts imageio-ffmpeg onnxruntime torchdiffeq open_clip_torch

mkdir -p "$NODES_DIR"
cd "$NODES_DIR"

install_node() {
    local REPO_URL="$1" DIR_NAME="$2" PIN="$3" EXCLUDE="$4"
    echo "-> Installing node: $DIR_NAME"
    if [ ! -d "$DIR_NAME/.git" ]; then
        rm -rf "$DIR_NAME"
        git clone --depth 1 -q "$REPO_URL" "$DIR_NAME" || return 1
    fi
    if [ -n "$PIN" ]; then
        (cd "$DIR_NAME" && git fetch --depth 1 --force origin "$PIN" >/dev/null 2>&1 && git checkout --force FETCH_HEAD >/dev/null 2>&1) || true
    fi
    if [ -f "$DIR_NAME/requirements.txt" ]; then
        local TMP_REQ; TMP_REQ=$(mktemp)
        if [ -n "$EXCLUDE" ]; then
            grep -v -i -E "$EXCLUDE" "$DIR_NAME/requirements.txt" > "$TMP_REQ"
        else
            cp "$DIR_NAME/requirements.txt" "$TMP_REQ"
        fi
        $PIP_EXEC install -q -c /opt/da/constraints.txt -r "$TMP_REQ" || true
        rm -f "$TMP_REQ"
    fi
}

# Core + DaSiWa (needed for RTX VSR 2K and MiniMax H3)
install_node 'https://github.com/kijai/ComfyUI-KJNodes'                 'ComfyUI-KJNodes'            'ab72eda7ffad6280422d71ab7d54d3fb87c0ba18' ''
install_node 'https://github.com/city96/ComfyUI-GGUF'                   'ComfyUI-GGUF'               '6ea2651e7df66d7585f6ffee804b20e92fb38b8a' ''
install_node 'https://github.com/darksidewalker/ComfyUI-DaSiWa-Nodes'   'ComfyUI-DaSiWa-Nodes'       'c52b1704d8250d1205515f1ce39c5d6c9ed9cd32' '^(llama-cpp-python|nvidia-vfx|amd-adlx)'
install_node 'https://github.com/rgthree/rgthree-comfy'                 'rgthree-comfy'              'bc48c6aaeca87bedbc14245d89f9bc6be37a630e' ''
install_node 'https://github.com/ltdrdata/ComfyUI-Impact-Pack'          'ComfyUI-Impact-Pack'        'eace4a9059908330936c6514f35f5e0c84935394' '^git\+https://github\.com/facebookresearch/sam2'
install_node 'https://github.com/ltdrdata/ComfyUI-Inspire-Pack'         'ComfyUI-Inspire-Pack'       'd23db9aa544de9a6d4c609cb7005fa9e0d42031d' '^opencv-python[[:space:]]*$'
install_node 'https://github.com/yolain/ComfyUI-Easy-Use'               'ComfyUI-Easy-Use'           'b0b47ca1372117fce575d9e744655344ebff6bef' ''
install_node 'https://github.com/adieyal/comfyui-dynamicprompts'        'comfyui-dynamicprompts'     '0cda22b2cb4e71ade4c748d0f0e23b3b17be4ebd' ''
install_node 'https://github.com/ltdrdata/was-node-suite-comfyui'       'was-node-suite-comfyui'     '44de705818d4663fefefde57ffe0ea5a9ea39df4' '^(fairscale|git\+)'

if [ "$MODE" = "wan" ] || [ "$MODE" = "both" ]; then
    install_node 'https://github.com/Kijai/ComfyUI-WanVideoWrapper'       'ComfyUI-WanVideoWrapper'      '' ''
    install_node 'https://github.com/Kosinkadink/ComfyUI-VideoHelperSuite' 'ComfyUI-VideoHelperSuite'    '' '^opencv-python[[:space:]]*$'
    install_node 'https://github.com/Fannovel16/ComfyUI-Frame-Interpolation' 'ComfyUI-Frame-Interpolation' '' '^opencv-python[[:space:]]*$'
    install_node 'https://github.com/pythongosssss/ComfyUI-Custom-Scripts' 'ComfyUI-Custom-Scripts'      '' ''
    install_node 'https://github.com/kijai/ComfyUI-MMAudio'               'ComfyUI-MMAudio'              '' '^(torch($|==|>=)|torchaudio|torchvision)'
fi

# Patch DaSiWa Director to accept external_image_overwrite
$PY_EXEC - "$NODES_DIR/ComfyUI-DaSiWa-Nodes/nodes/nodes_minimax_h3_director.py" <<'PYEOF'
import sys
path = sys.argv[1]
s = open(path, encoding="utf-8", newline="").read()
if "external_image_overwrite" in s:
    sys.exit(0)
edits = [
    ('''                "external_prompt_overwrite": ("STRING", {"default": "", "multiline": True, "forceInput": True}),
''',
     '''                "external_prompt_overwrite": ("STRING", {"default": "", "multiline": True, "forceInput": True}),
                "external_image_overwrite": ("IMAGE", {"forceInput": True,
                    "tooltip": "First frame for I2VA/FL2VA from another node."}),
''', 1),
    ("external_prompt_overwrite=None, frame_rate=24.0):",
     "external_prompt_overwrite=None, frame_rate=24.0, external_image_overwrite=None):", 2),
    ('''        tag_map = _refmod_tag_map(refmod_items, ref_images, ref_videos, ref_video_audios, ref_audios)
''',
     '''        if external_image_overwrite is not None and not continuing and mode in ("I2VA", "FL2VA"):
            external_frame = external_image_overwrite
            if hasattr(external_frame, "shape") and len(external_frame.shape) == 4:
                external_frame = external_frame[:1]
            first_frame = scale_input_media(external_frame, input_scaling, width, height)

        tag_map = _refmod_tag_map(refmod_items, ref_images, ref_videos, ref_video_audios, ref_audios)
''', 1),
]
for old, new, count in edits:
    assert s.count(old) == count
    s = s.replace(old, new)
open(path, "w", encoding="utf-8", newline="").write(s)
PYEOF

# NVIDIA VFX SDK for RTX VSR Ultra 2K
$PIP_EXEC install -q -c /opt/da/constraints.txt nvidia-vfx --extra-index-url https://pypi.nvidia.com/

dl_aria() {
    local URL="$1" DIR="$2" FNAME="$3"
    mkdir -p "$DIR/$(dirname "$FNAME")"
    [ -s "$DIR/$FNAME" ] && return 0
    aria2c -x 16 -s 16 -k 1M --file-allocation=none --console-log-level=warn --summary-interval=0 \
        -d "$DIR/$(dirname "$FNAME")" -o "$(basename "$FNAME")" "$URL" \
        || wget -q --tries=3 --timeout=30 -c "$URL" -O "$DIR/$FNAME"
}

# Shared Abliterated Qwen3-VL 4B (falls back to official HF if no CivitAI token)
if [ -n "$CIVITAI_TOKEN" ]; then
    LOC=$(curl -s -o /dev/null -w '%{redirect_url}' -H "Authorization: Bearer $CIVITAI_TOKEN" "https://civitai.red/api/download/models/3070870")
    [ -n "$LOC" ] && dl_aria "$LOC" "$MODELS_DIR/text_encoders" "qwen3vl_4b_fp8_scaled.safetensors"
fi
[ ! -s "$MODELS_DIR/text_encoders/qwen3vl_4b_fp8_scaled.safetensors" ] && \
    dl_aria "https://huggingface.co/Comfy-Org/Qwen3-VL/resolve/main/text_encoders/qwen3vl_4b_fp8_scaled.safetensors" "$MODELS_DIR/text_encoders" "qwen3vl_4b_fp8_scaled.safetensors"

if [ "$MODE" = "h3" ] || [ "$MODE" = "both" ]; then
    HF_H3="https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main"
    dl_aria "https://huggingface.co/jeuzu/Dasiwa_MiniMax_H3_V4_int8/resolve/60dcbbba48120d6c8d9a936c2016995818326b4e/DasiwaMinimaxH3_V4_int8.safetensors" "$MODELS_DIR/diffusion_models" "MiniMaxH3/dasiwa_minimax_h3_ref2va_v4_pruned_int8.safetensors"
    dl_aria "$HF_H3/text_encoders/qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors" "$MODELS_DIR/text_encoders" "qwen3vl_32b_minimax_h3_nvfp4_awq.safetensors"
    dl_aria "https://huggingface.co/Kijai/MiniMax-H3-experimental/resolve/main/minimax_h3_video_vae_int8_convrot.safetensors" "$MODELS_DIR/vae" "MiniMaxH3/minimax_h3_video_vae_int8_convrot.safetensors"
    dl_aria "$HF_H3/vae/minimax_h3_audio_vae_fp32.safetensors" "$MODELS_DIR/vae" "MiniMaxH3/minimax_h3_audio_vae_fp32.safetensors"
    dl_aria "https://huggingface.co/Kijai/MiniMax-H3-TAE/resolve/main/vae_approx/taeh3.safetensors" "$MODELS_DIR/vae_approx" "taeh3.safetensors"
    dl_aria "$HF_H3/loras/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors" "$MODELS_DIR/loras" "MiniMaxH3/minimax_h3_fl2v_turbo_8step_v1.0_comfyui_bf16.safetensors"
fi

if [ "$MODE" = "wan" ] || [ "$MODE" = "both" ]; then
    dl_aria "https://huggingface.co/dci05049/wan-video/resolve/main/nsfw_wan_umt5-xxl_fp8_scaled.safetensors" "$MODELS_DIR/text_encoders" "nsfw_wan_umt5-xxl_fp8_scaled.safetensors"
    dl_aria "https://huggingface.co/dci05049/wan-video/resolve/main/Wan2.2_Remix_NSFW_i2v_14b_high_lighting_v2.0.safetensors" "$MODELS_DIR/diffusion_models" "Wan2.2_Remix_NSFW_i2v_14b_high_lighting_v2.0.safetensors"
    dl_aria "https://huggingface.co/dci05049/wan-video/resolve/main/Wan2.2_Remix_NSFW_i2v_14b_low_lighting_v2.0.safetensors" "$MODELS_DIR/diffusion_models" "Wan2.2_Remix_NSFW_i2v_14b_low_lighting_v2.0.safetensors"
    dl_aria "https://huggingface.co/Comfy-Org/Wan_2.1_ComfyUI_repackaged/resolve/main/split_files/vae/wan_2.1_vae.safetensors" "$MODELS_DIR/vae" "wan_2.1_vae.safetensors"
    HF_MM="https://huggingface.co/Kijai/MMAudio_safetensors/resolve/main"
    dl_aria "$HF_MM/mmaudio_large_44k_v2_fp16.safetensors" "$MODELS_DIR/mmaudio" "mmaudio_large_44k_v2_fp16.safetensors"
    dl_aria "$HF_MM/mmaudio_synchformer_fp16.safetensors" "$MODELS_DIR/mmaudio" "mmaudio_synchformer_fp16.safetensors"
    dl_aria "$HF_MM/mmaudio_vae_44k_fp16.safetensors" "$MODELS_DIR/mmaudio" "mmaudio_vae_44k_fp16.safetensors"
    dl_aria "$HF_MM/apple_DFN5B-CLIP-ViT-H-14-384_fp16.safetensors" "$MODELS_DIR/mmaudio" "apple_DFN5B-CLIP-ViT-H-14-384_fp16.safetensors"
fi

echo "=== RTX 5090 PROVISIONING COMPLETE (MODE=$MODE) ==="
