#!/usr/bin/env bash
set -euo pipefail

: "${ALIYUN_REGISTRY:?Set ALIYUN_REGISTRY}"
: "${ALIYUN_NAME_SPACE:?Set ALIYUN_NAME_SPACE}"
: "${ALIYUN_REGISTRY_USER:?Set ALIYUN_REGISTRY_USER}"
: "${ALIYUN_REGISTRY_PASSWORD:?Set ALIYUN_REGISTRY_PASSWORD}"

export DOCKER_CONFIG
DOCKER_CONFIG=$(mktemp -d)
trap 'rm -rf "$DOCKER_CONFIG"' EXIT

printf '%s\n' "$ALIYUN_REGISTRY_PASSWORD" |
    crane auth login "$ALIYUN_REGISTRY" --username "$ALIYUN_REGISTRY_USER" --password-stdin

declare -A first_namespace=() duplicate_images=()
sources=() names=() tags=() namespaces=() aliases=() platforms=()

while IFS= read -r line || [[ -n "$line" ]]; do
    read -ra fields <<< "$line"
    [[ ${#fields[@]} -eq 0 || ${fields[0]} == \#* ]] && continue

    alias_name=
    platform=
    index=0
    while (( index < ${#fields[@]} - 1 )); do
        option=${fields[index]}
        case "$option" in
            --alias=*|--platform=*) value=${option#*=} ;;
            --alias|--platform)
                index=$((index + 1))
                value=${fields[index]}
                ;;
            *) echo "Unsupported image option: $option" >&2; exit 1 ;;
        esac
        case "${option%%=*}" in
            --alias) alias_name=$value ;;
            --platform) platform=$value ;;
        esac
        index=$((index + 1))
    done
    if (( index != ${#fields[@]} - 1 )); then
        echo "Missing image reference: $line" >&2
        exit 1
    fi

    source=${fields[index]}
    repository=${source%%@*}
    name_tag=${repository##*/}
    name=${name_tag%%:*}
    tag=latest
    [[ $name_tag == *:* ]] && tag=${name_tag#*:}
    namespace=$(awk -F/ '{if (NF==3) print $2; else if (NF==2) print $1}' <<< "$repository")

    if [[ ! -v first_namespace[$name] ]]; then
        first_namespace[$name]=$namespace
    elif [[ ${first_namespace[$name]} != "$namespace" ]]; then
        duplicate_images[$name]=1
    fi

    sources+=("$source")
    names+=("$name")
    tags+=("$tag")
    namespaces+=("$namespace")
    aliases+=("$alias_name")
    platforms+=("$platform")
done < images.txt

for index in "${!sources[@]}"; do
    name=${names[index]}
    namespace=${namespaces[index]}
    platform=${platforms[index]}
    prefix=
    if [[ -n "$platform" ]]; then
        prefix="${platform//\//_}_"
    fi
    if [[ -n "$namespace" && -v duplicate_images[$name] ]]; then
        prefix+="${namespace}_"
    fi

    destination="$ALIYUN_REGISTRY/$ALIYUN_NAME_SPACE/$prefix${aliases[index]:-$name}:${tags[index]}"
    # Copy one platform, matching the previous Docker workflow on ubuntu-latest.
    echo "Copying ${sources[index]} to $destination (${platform:-linux/amd64})"
    crane copy --platform "${platform:-linux/amd64}" "${sources[index]}" "$destination"
done
