#!/usr/bin/env bash
set -euo pipefail

# VS Code Extension Security Audit Script
# Queries the VS Code Marketplace API to flag potentially risky extensions.

CLEAN_DUPLICATES=false
REMOVE_FLAGS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --clean) CLEAN_DUPLICATES=true; shift ;;
        --remove) shift; IFS=',' read -ra REMOVE_FLAGS <<< "$1"; shift ;;
        --help)
            echo "Usage: $(basename "$0") [OPTIONS]"
            echo "  --clean              Remove old duplicate extension versions"
            echo "  --remove FLAGS       Uninstall extensions matching ALL given flags (comma-separated)"
            echo "                       Available flags: not-found, unverified, stale, low-installs,"
            echo "                       low-rating, no-ratings, duplicate-versions"
            echo "  Examples:"
            echo "    $(basename "$0") --remove not-found"
            echo "    $(basename "$0") --remove unverified,stale"
            exit 0 ;;
        *) echo "Unknown option: $1. Use --help for usage."; exit 1 ;;
    esac
done

STALE_MONTHS=12
MIN_INSTALLS=10000
MIN_RATING=2.0
MIN_RATING_COUNT=5
BATCH_SIZE=20

# Colors
RED='\033[0;31m'
YELLOW='\033[1;33m'
GREEN='\033[0;32m'
BOLD='\033[1m'
DIM='\033[2m'
RESET='\033[0m'

# Check dependencies
for cmd in code curl jq bc; do
    if ! command -v "$cmd" &>/dev/null; then
        echo "Error: $cmd is not installed." >&2
        if [[ "$cmd" == "jq" ]]; then
            echo "Install with: brew install jq" >&2
        fi
        exit 1
    fi
done

# Collect installed extensions
echo -e "${DIM}Collecting installed extensions...${RESET}"
extensions=()
while IFS= read -r line; do
    extensions+=("$line")
done < <(code --list-extensions 2>/dev/null)

if [[ ${#extensions[@]} -eq 0 ]]; then
    echo "No VS Code extensions found."
    exit 0
fi

ext_count=${#extensions[@]}
echo -e "${DIM}Found $ext_count extensions. Querying marketplace...${RESET}"

# Build marketplace API query for a batch of extensions
build_query() {
    local criteria=""
    for ext in "$@"; do
        if [[ -n "$criteria" ]]; then
            criteria+=","
        fi
        criteria+="{\"filterType\":7,\"value\":\"$ext\"}"
    done
    cat <<QUERY
{
  "assetTypes": [],
  "filters": [{
    "criteria": [$criteria],
    "direction": 2,
    "pageSize": ${#},
    "pageNumber": 1,
    "sortBy": 0,
    "sortOrder": 0
  }],
  "flags": 950
}
QUERY
}

# Query the marketplace in batches
all_results="[]"
for ((i = 0; i < ext_count; i += BATCH_SIZE)); do
    batch=("${extensions[@]:i:BATCH_SIZE}")
    query=$(build_query "${batch[@]}")

    response=$(curl -s -X POST \
        "https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery" \
        -H "Content-Type: application/json" \
        -H "Accept: application/json;api-version=6.1-preview.1" \
        -d "$query" 2>/dev/null)

    batch_results=$(echo "$response" | jq -r '.results[0].extensions // []')
    all_results=$(echo "$all_results" "$batch_results" | jq -s 'add')
done

# Detect duplicate extension versions (multiple versions in extensions dir)
duplicate_list=""
ext_dir="$HOME/.vscode/extensions"
if [[ -d "$ext_dir" ]]; then
    duplicate_list=$(ls -1 "$ext_dir" 2>/dev/null \
        | sed 's/-[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*$//' \
        | sort | uniq -d || true)
fi

# Remove duplicate extension versions, keeping only the latest
remove_duplicates() {
    if [[ -z "$duplicate_list" ]]; then
        echo "No duplicate extension versions found."
        return
    fi
    echo -e "${BOLD}Removing old duplicate extension versions...${RESET}"
    while IFS= read -r dup_name; do
        [[ -z "$dup_name" ]] && continue
        # List all version dirs for this extension, sorted by version (newest last)
        versions=()
        while IFS= read -r vdir; do
            versions+=("$vdir")
        done < <(ls -1d "$ext_dir/${dup_name}"-[0-9]* 2>/dev/null | sort -t- -k2 -V)
        if (( ${#versions[@]} <= 1 )); then
            continue
        fi
        # Keep the last (newest), remove the rest
        newest="${versions[${#versions[@]}-1]}"
        for vdir in "${versions[@]}"; do
            if [[ "$vdir" == "$newest" ]]; then
                continue
            fi
            echo -e "  ${RED}Removing${RESET} ${vdir##*/}"
            rm -rf "$vdir"
        done
        echo -e "  ${GREEN}Kept${RESET}    ${newest##*/}"
    done <<< "$duplicate_list"
    echo -e "${BOLD}Done.${RESET}\n"
}

if [[ "$CLEAN_DUPLICATES" == true ]]; then
    remove_duplicates
fi

has_duplicate() {
    local ext_lower
    ext_lower=$(echo "$1" | tr '[:upper:]' '[:lower:]')
    echo "$duplicate_list" | grep -qi "^${ext_lower}$" 2>/dev/null
}

# Cutoff date for staleness
stale_cutoff=$(date -v-${STALE_MONTHS}m +%Y-%m-%dT%H:%M:%S 2>/dev/null || \
    date -d "$STALE_MONTHS months ago" +%Y-%m-%dT%H:%M:%S 2>/dev/null)

# Format install count
fmt_installs() {
    local n=$1
    if (( n >= 1000000 )); then
        printf "%.1fM" "$(echo "scale=1; $n / 1000000" | bc)"
    elif (( n >= 1000 )); then
        printf "%.1fK" "$(echo "scale=1; $n / 1000" | bc)"
    else
        printf "%d" "$n"
    fi
}

# Print header
printf "\n${BOLD}%-40s %-12s %-15s %-10s %s${RESET}\n" \
    "Extension" "Installs" "Last Updated" "Verified" "Flags"
printf '%95s\n' '' | tr ' ' '─'

flagged_count=0
not_found_count=0
remove_list=()

# Check if extension flags match all requested remove flags
should_remove() {
    local -a ext_flags=()
    shift  # skip ext_id
    if [[ $# -gt 0 ]]; then
        ext_flags=("$@")
    fi
    if [[ ${#REMOVE_FLAGS[@]} -eq 0 ]]; then
        return 1
    fi
    for rf in "${REMOVE_FLAGS[@]}"; do
        local found=false
        for ef in "${ext_flags[@]+"${ext_flags[@]}"}"; do
            if [[ "$ef" == "$rf" ]]; then
                found=true
                break
            fi
        done
        if [[ "$found" != true ]]; then
            return 1
        fi
    done
    return 0
}

for ext_id in "${extensions[@]}"; do
    publisher=$(echo "$ext_id" | cut -d. -f1)
    name=$(echo "$ext_id" | cut -d. -f2-)

    # Find this extension in results
    ext_data=$(echo "$all_results" | jq -r --arg p "$publisher" --arg n "$name" \
        '[.[] | select(.publisher.publisherName == $p and .extensionName == $n)] | first // empty')

    if [[ -z "$ext_data" || "$ext_data" == "null" ]]; then
        printf "${DIM}%-40s %-12s %-15s %-10s${RESET} ${YELLOW}not found in marketplace${RESET}\n" \
            "$ext_id" "—" "—" "—"
        ((not_found_count++)) || true
        if should_remove "$ext_id" "not-found"; then
            remove_list+=("$ext_id")
        fi
        continue
    fi

    # Extract fields
    verified=$(echo "$ext_data" | jq -r '.publisher.isDomainVerified // false')
    last_updated=$(echo "$ext_data" | jq -r '.versions[0].lastUpdated // empty' | cut -dT -f1)

    installs=$(echo "$ext_data" | jq -r \
        '[.statistics[]? | select(.statisticName == "install")] | first | .value // 0' | cut -d. -f1)
    avg_rating=$(echo "$ext_data" | jq -r \
        '[.statistics[]? | select(.statisticName == "averagerating")] | first | .value // 0')
    rating_count=$(echo "$ext_data" | jq -r \
        '[.statistics[]? | select(.statisticName == "ratingcount")] | first | .value // 0' | cut -d. -f1)

    # Build flags
    flags=()

    if [[ "$verified" != "true" ]]; then
        flags+=("unverified")
    fi

    if (( installs < MIN_INSTALLS )); then
        flags+=("low-installs")
    fi

    if [[ -n "$last_updated" && -n "$stale_cutoff" ]]; then
        last_ts="${last_updated}T00:00:00"
        if [[ "$last_ts" < "$stale_cutoff" ]]; then
            flags+=("stale")
        fi
    fi

    if [[ -n "$rating_count" && "$rating_count" != "null" && "$rating_count" -ge "$MIN_RATING_COUNT" ]]; then
        rating_int=$(printf "%.0f" "$(echo "$avg_rating * 10" | bc)" 2>/dev/null || echo 0)
        min_int=$(printf "%.0f" "$(echo "$MIN_RATING * 10" | bc)" 2>/dev/null || echo 20)
        if (( rating_int < min_int )); then
            flags+=("low-rating")
        fi
    elif [[ -z "$rating_count" || "$rating_count" == "null" || "$rating_count" -eq 0 ]]; then
        flags+=("no-ratings")
    fi

    if has_duplicate "$ext_id"; then
        flags+=("duplicate-versions")
    fi

    # Check if this extension should be removed
    if should_remove "$ext_id" "${flags[@]+"${flags[@]}"}"; then
        remove_list+=("$ext_id")
    fi

    # Format output
    if [[ "$verified" == "true" ]]; then
        ver_display="${GREEN}✓${RESET}"
    else
        ver_display="${RED}✗${RESET}"
    fi

    installs_display=$(fmt_installs "$installs")

    if [[ ${#flags[@]} -gt 0 ]]; then
        ((flagged_count++)) || true
        flag_str=$(IFS=', '; echo "${flags[*]}")
        printf "%-40s %-12s %-15s %-10b ${YELLOW}⚠ %s${RESET}\n" \
            "$ext_id" "$installs_display" "$last_updated" "$ver_display" "$flag_str"
    else
        printf "%-40s %-12s %-15s %-10b\n" \
            "$ext_id" "$installs_display" "$last_updated" "$ver_display"
    fi
done

# Summary
printf '\n%95s' '' | tr ' ' '─'
printf "\n${BOLD}Summary:${RESET} $ext_count extensions audited"
if (( flagged_count > 0 )); then
    printf ", ${YELLOW}$flagged_count flagged${RESET}"
fi
if (( not_found_count > 0 )); then
    printf ", ${DIM}$not_found_count not found in marketplace${RESET}"
fi
printf "\n\n"

# Remove flagged extensions
if [[ ${#remove_list[@]} -gt 0 ]]; then
    echo -e "${BOLD}Extensions matching --remove ${REMOVE_FLAGS[*]}:${RESET}"
    for ext_id in "${remove_list[@]}"; do
        echo "  $ext_id"
    done
    echo ""
    read -rp "Uninstall these ${#remove_list[@]} extension(s)? [y/N] " confirm
    if [[ "$confirm" =~ ^[Yy]$ ]]; then
        for ext_id in "${remove_list[@]}"; do
            echo -e "  ${RED}Uninstalling${RESET} $ext_id..."
            code --uninstall-extension "$ext_id" 2>/dev/null || echo "    Failed to uninstall $ext_id"
        done
        echo -e "${BOLD}Done.${RESET}"
    else
        echo "Aborted."
    fi
elif [[ ${#REMOVE_FLAGS[@]} -gt 0 ]]; then
    echo "No extensions matched --remove ${REMOVE_FLAGS[*]}"
fi
