#!/usr/bin/env bash
set -euo pipefail

REPO="PedroMira2/FS22_AutoDirector"
ASSET_NAME="FS22_AutoDirector.zip"

if [[ "$(uname -s)" == "Darwin" ]]; then
    MODS_DIR="${HOME}/Library/Application Support/FarmingSimulator2022/mods"
else
    MODS_DIR="${HOME}/.local/share/Steam/steamapps/compatdata/1248130/pfx/drive_c/users/steamuser/Documents/My Games/FarmingSimulator2022/mods"
fi

mkdir -p "${MODS_DIR}" 2>/dev/null || true

# If folder is not writable, automatically request sudo elevation
if [[ ! -w "${MODS_DIR}" ]]; then
    echo "Sem permissao de escrita em ${MODS_DIR}; solicitando sudo..."
    exec sudo -E bash "$0" "$@"
fi

echo "Pasta de mods: ${MODS_DIR}"

AUTH_ARGS=()
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    AUTH_ARGS=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
fi

RELEASE_JSON=$(curl -fsSL "${AUTH_ARGS[@]}" -H "User-Agent: FS22_AutoDirector_Updater" "https://api.github.com/repos/${REPO}/releases/latest")
TAG=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])' <<< "${RELEASE_JSON}")
ASSET_URL=$(python3 -c 'import json,sys; a=[x for x in json.load(sys.stdin)["assets"] if x["name"]=="'"${ASSET_NAME}"'"]; print(a[0]["url"] if a else "")' <<< "${RELEASE_JSON}")

if [[ -z "${ASSET_URL}" ]]; then
    echo "ERRO: ${ASSET_NAME} nao encontrado na release ${TAG}."
    exit 1
fi

echo "Baixando ${TAG}..."
curl -fsSL -L "${AUTH_ARGS[@]}" -H "User-Agent: FS22_AutoDirector_Updater" -H "Accept: application/octet-stream" "${ASSET_URL}" -o "${MODS_DIR}/${ASSET_NAME}"
echo "Atualizado com sucesso para ${TAG} em ${MODS_DIR}/${ASSET_NAME}!"
