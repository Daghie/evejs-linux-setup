# EveJS Universal Linux Setup v1.24.3

Installs, updates and looks after **stock EveJS** (release 261126.2 or newer) on Linux, with a
copied EVE client running under Steam Proton. Since v1.24 it can also install and update
**Living Universe (LU)** from its GitHub releases (see *Living Universe* below).

## Platforms

- **Standard Linux (x86_64):** npm installs the release's exact lockfiles, the Rust Market
  programs are built locally, and the local HTTPS/CDN responder uses port 443.
- **SteamOS (x86_64):** uses the bundled portable runtime in `portable/steamos-x86_64/`
  (Node packages plus static Market/seeder programs). No compiler, Cargo, sudo, Pacman or
  read-only toggle is needed, and the local HTTPS/CDN responder uses port 8443.

## Installer menu

Run `./install-evejs-linux.sh` and choose:

1. **Install EveJS** into an existing empty folder.
2. **Update an existing installation** from a newer EveJS release ZIP (a Living Universe
   folder is updated from its GitHub release instead). Your world, Market,
   settings and certificates stay in place (see *Updating* below).
3. **Undo an update or reseed**: restore program files and/or data from a backup.
4. **Reseed the Market** of an existing installation with one of the install-time seed
   profiles (v1, v2, v3, or v4 Iron Man on EveJS 261108.1 and newer).
5. **Prepare/verify runtime compatibility**: re-checks an installation and refreshes the
   launcher, client pre-check and `tools/update-evejs-linux.sh` to this Setup's versions.
6. **List or delete backups.**
7. **Use a shared Proton prefix** for an existing installation (see *Proton prefix* below).
8. **Change which Proton build** an existing installation uses (see *Proton builds* below).
9. **Install EveJS + Living Universe combined** (menu entry `lu-install`; `--mode lu-install`): LU is a
   complete EveJS with Living Universe already in it, installed into one new empty folder.

Non-interactive use: `./install-evejs-linux.sh --help`.

## Living Universe (v1.24, tested against LU 261218.2)

- **Install:** `./install-evejs-linux.sh --mode lu-install` asks what to install:
  - **EveJS + Living Universe combined** (`--lu-plan lu`): one install in one new empty folder. (LU is a
    complete EveJS with Living Universe already included.)
  - **Two separate installs** (`--lu-plan both`): stock EveJS in one folder AND EveJS + Living Universe in another. Stock EveJS first, then LU in a
    second folder. Each gets its own EVE client copy (the client trusts one local CA at a time); both reuse
    the Proton build and prefix. Run one server at a time, they use the same ports. With `both`,
    `--client/--dest/--market` belong to stock and `--lu-client/--lu-dest/--lu-market` to LU.
  It downloads the latest release of `Daghie/living-universe` (or `--lu-tag vYYMMDD.N`, or a local
  `--lu-package LU-<rel>.tar.zst --lu-sha256 <hex|file>`), checks its SHA-256 and installs it with LU's own
  `tools/lu-update.js install`. Then the usual Linux install follows (Node 26, certificates, game database,
  client copy, Proton). `zstd` is needed.
- **Adding LU to an existing EveJS world is not possible yet.** LU installs always make a new world in a new
  folder and never touch an existing EveJS folder. LU plans a supported "adopt world" command for LU 1.0.1.
- **Sandbox options:** before the install starts you are asked whether to choose the LU Monitor's Sandbox
  options for the new world (skill training speed, industry speed, rat loot, starting ISK, AI pilot count and
  the LU feature switches). They are read from the release itself and saved through its own config manager, so
  the first start already runs with them. `--lu-sandbox default` skips the question; `--lu-sandbox FILE.json`
  (`{"<option id>": value}`) sets them without asking. Most can still be changed later in the LU Monitor.
- **Market:** the LU Standard Market that ships with the release is the default (`--lu-market lu`). The stock
  seeds v1-v4 can be chosen instead (`--lu-market v1`), after a warning that LU's market rules (starter shops,
  start stock, seed stations) may not work on them. All four install on LU (tested), but LU's market rules were designed for its own Standard Market.
- **Launcher:** an LU folder gets the Living Universe launcher (LU Monitor, Market topology sync).
  Before anything starts it asks GitHub for the latest LU release. If one is newer you are asked
  whether to update; **no** carries on with a normal start, **yes** shows LU's update plan, then
  applies exactly that plan (verified backup first, undo with `node tools/lu-update.js undo-update`),
  verifies the Market program with LU's own tool (it never touches LU Corp Operations, which stay at the release default). Set
  `EVEJS_LU_NO_UPDATE_CHECK=1` to skip the check.
- **Update from the Setup:** *Update* on an LU folder does the same without starting the game.
- **Not offered for LU folders:** restore, reseed and backups of this Setup (use `lu-update.js`
  `restore`, `list`, `undo-update`). **SteamOS portable mode does not support LU yet.**
- Release 261218.2 refuses folders made by launcher receipts from the public repo; folders made
  by this Setup use LU's full-install record and are accepted.

## Proton builds

The installer looks for Proton builds in two places under every Steam installation it finds
(`~/.steam/steam`, `~/.local/share/Steam`, the Flatpak Steam, `$XDG_DATA_HOME/Steam`, and the
library folders listed in `libraryfolders.vdf`):

- `steamapps/common/Proton*` — Valve's official releases, including Proton Experimental and
  Proton Hotfix. These rank first, and the newest numbered stable release is the automatic pick.
- `compatibilitytools.d/*` — community builds installed by ProtonUp-Qt and similar tools
  (GE-Proton, UMU-Proton). Any directory holding an executable `proton` counts. They are listed
  below every official build, newest prefix version first, and choosing one asks for a separate
  confirmation: neither Valve nor this Setup verifies them.

Every entry shows the prefix version the build creates (its `CURRENT_PREFIX_VERSION`, e.g.
`11.0-100`), which is also what decides which existing prefixes can be reused — see *Proton
prefix* below.

Menu option 8 points an existing installation at a different build: only its `.evejs-linux.conf`
changes, the previous Proton stays installed and the prefix is kept (an older Proton opening a
prefix a newer one used rebuilds Proton's own files in it; EVE settings stay). Start the launcher
again afterwards for the change to take effect. Non-interactive: `--proton <path>` skips the
questions, together with `--mode proton --existing <installation>`.

## Proton prefix (EVE settings)

The EVE client keeps its graphics and UI settings inside the Proton prefix. Earlier versions
made a new prefix for every installation, so those settings started from scratch each time.

From v1.17 a fresh installation looks in `~/.local/share/evejs-linux/prefixes/` for a prefix
an EveJS launcher already used (Proton files, Z: drive and EVE settings present) and offers to
reuse it, newest EVE use first. Prefixes made for any earlier EveJS version qualify, and the list
shows which version each one came from (for example `0.12.9-97ff901ca799 (EveJS 0.12.9, shared)`); the prefix you reuse is remembered in
`~/.local/share/evejs-linux/shared-prefix` and offered first next time. Choose
**Create a new prefix** for a clean one. Prefixes last used by a newer Proton generation than the
one you picked are not offered, because Proton would rebuild them. The comparison uses the
`major.minor` of the prefix version, so a prefix written by GE-Proton (`GE-Proton11-11`) still
qualifies for official Proton 11 (`11.0-100`); when a build reports a version that is not a plain
Valve version, the installer says what it compared.

Menu option 7 points an existing installation at a shared prefix; its old prefix stays on disk
until you delete it. Non-interactive: `--prefix reuse`, `--prefix new` or `--prefix <path>`.

## EVE client (launcher)

- **Renderer:** EVE uses DX11 by default. Launcher option **[V]** switches between DX11 and DX12
  (saved as `EVEJS_CLIENT_RENDERER` in `.evejs-linux.conf`); restart the client to use it. As in
  EveJS's own launcher, DX12 falls back to DX11 when the client has no `_trinity_dx12.dll`. EveJS
  has not fully verified DX12 yet.
- **Offline crash settings:** like EveJS's `Play.bat`, the launcher starts the client with
  `/noCrashReportUpload` and the local `/resfileserver`, and before each start it sets
  `sentry_io_dsn` (local EveJS proxy) and `breakpadUpload=0` in that client's `prefs.ini` inside the
  Proton prefix. Only those two lines change; the first change keeps `prefs.ini.evejs-offline-backup`.
- **Stopping:** each service window runs under a small supervisor, so stopping Market, Game or a
  client from the launcher closes its window normally instead of reporting a crashed `bash`
  (contributed by crw72).

## Updating

Every installation gets `tools/update-evejs-linux.sh`, the Linux twin of EveJS's own
`UpdateEveJS.bat`. Stop the launcher session (server, Market and clients) first.

```bash
tools/update-evejs-linux.sh update ~/Downloads/EveJS-<version>.zip --preview   # what would change
tools/update-evejs-linux.sh update ~/Downloads/EveJS-<version>.zip             # do it
tools/update-evejs-linux.sh list                                               # backups
tools/update-evejs-linux.sh restore                                            # undo the newest update
tools/update-evejs-linux.sh restore <backup> --program-only | --data-only
tools/update-evejs-linux.sh prune --keep 3
tools/update-evejs-linux.sh reseed-market v1|v2|v3|v4
```

What an update does:

- Follows the release's own `tools/Updater/update-policy.json`, exactly like the Windows
  updater: settings files (`config/*.json`) are kept, `_local/`, the Market data, compiled
  Market programs, `node_modules` and certificates are never touched, and files that are not
  part of a release (your own tools, `mods/`, the Linux launcher) are left alone.
- Moves the old program files to `_backup/pre-update-<version>-<stamp>/` and records what it
  installed in `.evejs-installed-files.json`.
- **Also copies your data** (world database, Market database, settings, certificates,
  launcher config) into the same backup folder, verified byte for byte, because an update can
  change the world on its first start. `restore` can therefore undo an update completely,
  and keeps the state it replaces as a `pre-restore-…` backup, so a restore can be undone too.
- Reinstalls Node packages only when the release changed them, runs the release's one-time
  sovereignty step, records the official release for the launcher, and prepares a Market
  server program for the new Market source (built with Cargo, or taken from the SteamOS bundle).

Installations reached through a symbolic link (for example `~/drives -> /mnt`) work from v1.18.1.
Older versions of `tools/update-evejs-linux.sh`, run from the linked path, stored the new Market
server program where the launcher does not look, so the launcher then reported *No verified
Market runtime build exists*. To repair such an installation, run this Setup and choose
**Prepare/verify runtime compatibility**.

Reseeding replaces every Market order (including your own and what they hold); hangars,
wallets and the rest of the world are untouched. The previous Market is backed up to
`_backup/pre-reseed-<stamp>/` and `restore` puts it back.

## Which EveJS releases the launcher accepts

The launcher runs stock EveJS whose Market server source is either in this Setup's audited
list (`compatibility/market-stock-v*.json`: 0.12.9, 261018.1, 261028.1, 261108.1, 261115.2, 261126.2 and 261130.2) or exactly what the official
release ZIP recorded by the installer or updater shipped (`_local/evejs-linux-setup/release.json`).
Living Universe, X-Patch and unknown source states fail closed.

## SteamOS bundle for a new EveJS release

The bundle is bound to the parts of a release it was built from (lockfile contents and each
Rust program's source), so it keeps working across releases that leave them unchanged. When a
release changes them, rebuild it on a Linux PC with podman or docker. The bundle in Setup v1.23
is built for EveJS 261126.2 (Node.js 26) and also fits 261130.2, which keeps the same lockfiles and Market source; on SteamOS, install older releases with the Setup version made for
them (261126.2: v1.21 or v1.22, 261115.2: v1.20, 261108.1: v1.19, 261028.1: v1.18.1).

```bash
tools/build-steamos-payload.sh ~/Downloads/EveJS-<version>.zip
```

## Release package, Node.js and client build (EveJS 261126.2)

- EveJS 261126.2 is downloaded as a wrapper zip that holds the release zip, the Windows updater zip
  and `SHA256SUMS.txt`. Pick the wrapper itself: Setup and the updater unpack the inner release zip
  and check it against `SHA256SUMS.txt` first.
- It needs **Node.js 26** (26.13.1 or newer). Setup uses a matching Node it finds, or offers a private
  copy under `~/.local/share/evejs-linux/node26`. Your own Node and older EveJS installs are not
  touched. Updating an install that ran on Node 24 switches it to Node 26 and reinstalls the Node packages.
- The EVE client is build **3724492**. EVE keeps its settings in a folder named after the client's path,
  so a client copied to a new folder starts with fresh in-game settings even on a shared Proton prefix.
- **EVE client records.** 261126.2 builds part of its game database from tables read out of the EVE client with the
  client's own Windows Python, which only runs on Windows. Setup does this once through Proton, using the official
  Windows Python 3.10 (embeddable zip from python.org, SHA-256 checked), and keeps the result (about 480 MB) in
  `~/.local/share/evejs-linux/client-records/<build>` for every install of that build. To skip the Proton step, pass
  `--client-records <folder holding records.json>` (made on Windows with `CreateDatabase.bat --export-client-records`) or
  set `EVEJS_CLIENT_RECORDS_ROOT`. CCP's SDE archive (3720952) is stamped as the client build, as the release's own
  `CreateDatabase.bat` does.
- EveJS 261130.2 moves the save from schema 35 to 36 (it also retires the old AIR career goal data). Updating from 261126.2
  rebuilds the save through the release's own `upgrade-legacy-save.js` step and keeps the original in `backup-<date>-pre-schema-36`
  next to it; this can take several minutes.
- Updating from an earlier release also converts an old save and refreshes the generated game data (the update
  prints what it does). The launcher refuses the old client until you set up a build 3724492 copy.

## Fresh installation

Choose **1**, select the EveJS release ZIP, a separate copied EVE client (build named by the
release, currently 3724492) with its resource cache, your normal official Steam Proton, and a
new empty EveJS destination. Market v1 remains the recommended first profile.

Market **v4 "Iron Man"** (EveJS 261108.1 and newer) seeds only authentic NPC station orders from
the Tranquility snapshot (blueprint originals, skillbooks, command centers, trade goods); everything
else has to be made or found in game. It downloads the snapshot like v2 and shares its cache.
