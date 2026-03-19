# vscode-ext-audit

A shell script that audits your installed VS Code extensions for security risks by querying the VS Code Marketplace API.

## What it does

The script collects your installed extensions via `code --list-extensions`, queries the public Marketplace API for metadata, and flags extensions based on these risk heuristics:

| Flag | Condition |
|------|-----------|
| **unverified** | Publisher has no verified domain |
| **low-installs** | Fewer than 10,000 installs |
| **stale** | Not updated in 12+ months |
| **low-rating** | Average rating below 2.0 (with 5+ ratings) |
| **no-ratings** | Zero ratings |
| **duplicate-versions** | Multiple versions found in `~/.vscode/extensions/` |

Extensions not found in the Marketplace (e.g., Cursor-specific or privately distributed) are reported separately.

## Requirements

- **`code`** — VS Code CLI (ships with VS Code)
- **`curl`** — HTTP client
- **`jq`** — JSON processor (`brew install jq` on macOS, `apt install jq` on Debian/Ubuntu)
- **`bc`** — Calculator for floating-point arithmetic (`brew install bc` on macOS, `apt install bc` on Debian/Ubuntu)

## Usage

```bash
# Run the audit
./vscode-ext-audit.sh

# Remove old duplicate extension versions from ~/.vscode/extensions/
./vscode-ext-audit.sh --clean

# Uninstall extensions not found in the marketplace (prompts for confirmation)
./vscode-ext-audit.sh --remove not-found

# Uninstall extensions that are both unverified AND stale
./vscode-ext-audit.sh --remove unverified,stale

# Combine options
./vscode-ext-audit.sh --clean --remove not-found
```

### Options

| Flag | Description |
|------|-------------|
| `--clean` | Delete older duplicate version directories from `~/.vscode/extensions/`, keeping only the newest |
| `--remove FLAGS` | After the audit, uninstall extensions matching **all** given flags (comma-separated). Prompts for confirmation before uninstalling. |
| `--help` | Show usage information |

Available flags for `--remove`: `not-found`, `unverified`, `stale`, `low-installs`, `low-rating`, `no-ratings`, `duplicate-versions`

### Sample output

```
Extension                                Installs     Last Updated    Verified   Flags
───────────────────────────────────────────────────────────────────────────────────────────────
ms-python.python                         209M         2026-03-12      ✓
mhutchie.git-graph                       13.7M        2021-04-05      ✗          ⚠ unverified, stale
rubocop.vscode-rubocop                   83.8K        2025-06-22      ✗          ⚠ unverified

───────────────────────────────────────────────────────────────────────────────────────────────
Summary: 27 extensions audited, 9 flagged, 10 not found in marketplace
```

## Configuration

Thresholds are defined at the top of the script:

```bash
STALE_MONTHS=12       # months since last update to consider stale
MIN_INSTALLS=10000    # install count below this triggers low-installs flag
MIN_RATING=2.0        # average rating below this triggers low-rating flag
MIN_RATING_COUNT=5    # minimum ratings needed before checking average
BATCH_SIZE=20         # extensions per API request
```

## How it works

1. Lists installed extensions with `code --list-extensions`
2. Batches them into groups of 20 and queries the [VS Code Marketplace API](https://marketplace.visualstudio.com/_apis/public/gallery/extensionquery) (no auth required)
3. Extracts `publisher.isDomainVerified`, install/rating statistics, and `lastUpdated` from the response
4. Scans `~/.vscode/extensions/` for duplicate version directories
5. Prints a color-coded table with flags and a summary
6. Optionally cleans up duplicate versions (`--clean`) or uninstalls flagged extensions (`--remove`)

## License

MIT
