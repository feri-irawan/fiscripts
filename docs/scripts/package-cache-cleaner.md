# package-cache-cleaner

Show how much disk space your package manager caches use, largest first, and
clean the ones you pick.

## Support

- Runtime: Bash
- Variant: `bash`
- Tested platform: Linux
- Version: `1.1.0`
- Distribution artifact: [`scripts/bash/package-cache-cleaner.sh`](../../scripts/bash/package-cache-cleaner.sh)
- No third-party package is required to run it. Cleaning the npm, pnpm, Bun,
  pip, or uv cache requires that tool to be installed.

The script uses the standard commands `awk`, `dirname`, `du`, `mkdir`,
`mktemp`, `rm`, and `sort`.

## Usage

```bash
# Show the report, then pick caches to clean.
./scripts/bash/package-cache-cleaner.sh

# Only show the report.
./scripts/bash/package-cache-cleaner.sh --list

./scripts/bash/package-cache-cleaner.sh --help
./scripts/bash/package-cache-cleaner.sh --version
```

### Download without cloning

Review the script before running it:

```bash
curl -fsSLO https://raw.githubusercontent.com/feri-irawan/fiscripts/v1.2.0/scripts/bash/package-cache-cleaner.sh
less package-cache-cleaner.sh
bash package-cache-cleaner.sh
```

Do not pipe the script into `bash`. The picker needs the keyboard, so only the
report would be shown.

### Example output

```text
Found 3 package caches. Calculating sizes...

No.   Size       Tool      Location
----  ---------- --------  ------------------
1     23G        Gradle    ~/.gradle/caches
2     2.5G       npm       ~/.npm/_cacache
3     111M       pip       ~/.cache/pip

Estimated total: 26G
```

Without a terminal, for example in a pipe or a cron job, only the report is
shown.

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
| Yarn | `~/.cache/yarn` | `YARN_CACHE_FOLDER`, `XDG_CACHE_HOME` |
| Yarn 2+ | `~/.yarn/berry/cache` | `YARN_GLOBAL_FOLDER`, `XDG_DATA_HOME` |
| Bun | `~/.bun/install/cache` | `BUN_INSTALL_CACHE_DIR`, `BUN_INSTALL`, `XDG_CACHE_HOME` |
| pip | `~/.cache/pip` | `PIP_CACHE_DIR`, `XDG_CACHE_HOME` |
| uv | `~/.cache/uv` | `UV_CACHE_DIR`, `XDG_CACHE_HOME` |
| Cargo | `~/.cargo/registry`, `~/.cargo/git` | `CARGO_HOME` |
| Gradle | `~/.gradle/caches` | `GRADLE_USER_HOME` |

## Cleaning

The selector works like the one in
[node-modules-cleaner](node-modules-cleaner.md#interactive-controls). Nothing is
selected at the start. After selection, the script shows what it will do to
each cache, and only continues when you type `DELETE` exactly.

You pick whole caches, not single packages inside one.

| Tool | How it is cleaned |
| --- | --- |
| npm | `npm cache clean --force` |
| pnpm | `pnpm store prune` |
| Bun | `bun pm cache rm` |
| pip | `pip3 cache purge` |
| uv | `uv cache clean` |
| Yarn, Yarn 2+, Cargo, Gradle | Deletes the entries recognized as part of the cache |

Things to know before cleaning:

- **pnpm** removes only packages that no project uses, so it can free much less
  than the size shown. The store is never deleted, because projects and global
  packages can link into it.
- **Bun** also removes packages cached by `bunx`, which are stored in the
  temporary directory. The cache is skipped if you use Bun's global store
  (`globalStore`), because projects then link into it and would break.
- **uv** also removes project environments that it keeps in its cache. It
  recreates them when needed. If you install with uv's `symlink` link mode,
  **do not clean this cache**: installed environments link into it and would
  break. The script skips it when `UV_LINK_MODE=symlink` is set, but cannot see
  the same setting in `uv.toml` or a `--link-mode` option used earlier.
- **Yarn 2+** projects that use Plug'n'Play load packages from the cache. Run
  `yarn install` in them afterwards.
- Close running installs and builds first, including Gradle daemons.

## Safety behavior

- Cleaning is not offered to root or through `sudo`.
- No automatic selection or `--yes` mode is provided.
- Package managers never run while reporting. When you confirm cleaning, only
  the ones you picked run. They run outside any project, so project settings
  cannot affect them, and with Corepack downloads turned off.
- For Yarn, Cargo, and Gradle, files that are not recognized as part of the
  cache are kept, and so is the cache folder itself.
- uv and Bun delete their whole cache folder. If it holds anything that is not
  part of their cache, it is skipped.
- Entries inside a cache that are links to another place are never followed.
  They are kept, or the cache is skipped if its tool would delete them.
- A cache is also skipped if its tool is not installed, if nothing in it looks
  like that tool's cache, if you do not have permission to change it, or if the
  folder contains your home directory. The reason is always shown.
- Every selected cache is checked again after you confirm.
- GNU `rm --one-file-system` is used when available to avoid crossing mount
  points.
- Cleaning is permanent. Packages are downloaded again when needed.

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
