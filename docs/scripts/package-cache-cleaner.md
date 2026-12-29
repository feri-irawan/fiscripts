# package-cache-cleaner

Show how much disk space your package manager caches use, largest first.

**This version only reports sizes. It never deletes or changes anything.**

## Support

- Runtime: Bash
- Variant: `bash`
- Tested platform: Linux
- Version: `1.0.0`
- Distribution artifact: [`scripts/bash/package-cache-cleaner.sh`](../../scripts/bash/package-cache-cleaner.sh)
- No package manager or third-party package is required to run it.

The script uses the standard commands `awk`, `dirname`, `du`, and `sort`.

## Usage

```bash
./scripts/bash/package-cache-cleaner.sh
./scripts/bash/package-cache-cleaner.sh --help
./scripts/bash/package-cache-cleaner.sh --version
```

Example output:

```text
Found 3 package caches. Calculating sizes...

No.   Size       Tool      Location
----  ---------- --------  ------------------
1     23G        Gradle    ~/.gradle/caches
2     2.5G       npm       ~/.npm/_cacache
3     111M       pip       ~/.cache/pip

Estimated total: 26G
Nothing was changed. This version only reports sizes.
```

Large caches can take a while to measure. Progress is shown when the script
runs in a terminal.

## Where it looks

Each tool's environment variables are checked first, then its default location.
Caches that do not exist are left out. A directory shared by several tools is
listed once, and a cache inside another one is counted once in the total.

| Tool | Default location | Environment variables |
| --- | --- | --- |
| npm | `~/.npm/_cacache` | `npm_config_cache` |
| pnpm | `~/.local/share/pnpm/store` | `pnpm_config_store_dir`, `npm_config_store_dir`, `PNPM_HOME`, `XDG_DATA_HOME` |
| Yarn 1 | `~/.cache/yarn` | `YARN_CACHE_FOLDER`, `XDG_CACHE_HOME` |
| Yarn 2+ | `~/.yarn/berry/cache` | `YARN_GLOBAL_FOLDER`, `XDG_DATA_HOME` |
| Bun | `~/.bun/install/cache` | `BUN_INSTALL_CACHE_DIR`, `BUN_INSTALL`, `XDG_CACHE_HOME` |
| pip | `~/.cache/pip` | `PIP_CACHE_DIR`, `XDG_CACHE_HOME` |
| uv | `~/.cache/uv` | `UV_CACHE_DIR`, `XDG_CACHE_HOME` |
| Cargo | `~/.cargo/registry`, `~/.cargo/git` | `CARGO_HOME` |
| Gradle | `~/.gradle/caches` | `GRADLE_USER_HOME` |

## Safety behavior

- The script only reads directory sizes. It has no option to delete anything.
- It never runs a package manager. Launchers such as Corepack can download
  code, and this script must not cause network activity.

## Limitations

- A location that is set only in a config file, such as `.npmrc` or
  `bunfig.toml`, is not detected.
- pnpm can keep an extra store on another drive, next to projects stored there.
  Only the main store is measured.
- Sizes are estimates of what cleaning would free. Bun, pnpm, and uv can share
  files between their cache and your projects, and shared files keep using
  space until every copy is removed.
- If some files or directories cannot be read, the script prints a warning. The
  affected sizes are incomplete, or the caches there are not shown.
- Only Linux is tested. The default locations of some tools differ on macOS.

## Tests

```bash
bash tests/bash/package-cache-cleaner.test.sh
```

The tests use a temporary home directory and never read your real caches.
