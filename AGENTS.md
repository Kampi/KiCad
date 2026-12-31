# Project Guidelines

KiCad library (symbols, footprints, 3D models, design blocks) with a project template and init scripts that create new KiCad projects from it. User documentation is in [README.md](README.md), the development workflow in [KiCad Workflow.md](KiCad%20Workflow.md), the rules for symbols, footprints and 3D models in [Library Standard.md](Library%20Standard.md). Link to them instead of repeating their content.

This file is the single source of the project guidelines for all AI coding agents. Tool-specific files only point to it:
[.github/copilot-instructions.md](.github/copilot-instructions.md) (GitHub Copilot) and [CLAUDE.md](CLAUDE.md) (Claude Code).
Change the guidelines here, not in those files.

## Scoped Rules

Read the matching rule file completely before changing a file in its scope. GitHub Copilot applies these files
automatically through their `applyTo` front matter, all other agents must open them themselves.

| Scope | Rule file |
| ----- | --------- |
| `Scripts/init-project.*` (init scripts) | [.github/instructions/init-scripts.instructions.md](.github/instructions/init-scripts.instructions.md) |
| `Template-Project/.github/workflows/**`, `Template-Project/.gitlab/**`, `Template-Project/.gitlab-ci.yml` (CI/CD pipelines) | [.github/instructions/ci-pipelines.instructions.md](.github/instructions/ci-pipelines.instructions.md) |

A new rule file needs the `description` and `applyTo` front matter and a row in this table.

## Architecture

- `Scripts/init-project.sh`, `Scripts/init-project.ps1`: Create a project from `Template-Project/` (copy, apply the project type and the PCB template, rename `hardware/` to the lowercase board name, replace the `${...}` placeholders, initialize Git).
- `Template-Project/` (Git submodule): Template for new projects
  - `hardware/`: KiCad project, KiBot configuration (`kibot_yaml/`), `CHANGELOG.md`, `kibot_launch.sh` and the PCB templates `Template - <manufacturer>_<thickness>_<layers>-layer.kicad_pcb`
  - `.github/workflows/`, `.gitlab/ci/`: CI/CD pipelines.
  - `.github/skills/create-dev-branch/`, `.github/skills/create-release/`: Agent skills for development branches and hardware releases. Keep them in sync: `create-dev-branch` prepares the state `create-release` expects
  - `.claude/skills/`: Pointers to the skills in `.github/skills/` for Claude Code. They contain no steps, only the same `name` and `description`. A new skill needs a pointer here
  - `firmware/`: Firmware profiles, the init scripts keep one of them: `blank`, `platformio` (ESP32, ESP-IDF via PlatformIO) and `esp-idf-component` (moved to the repository root)
  - `docs/pages.json`: Content of the project website (hardware outputs, software documentation), written by the init scripts. `scripts/python/build-pages.py` builds the website for GitHub/GitLab Pages
  - `scripts/`: Helper scripts of the generated projects (changelog, format, website)
- `Plugins/KiCad-Project-Initialization-Plugin/` (Git submodule, own repository): KiCad action plugin that creates projects from the template like the init scripts. `kicad_project_init.py` must create the same files as `init-project.sh`. Its template is the submodule `__Project__`
- `.github/skills/create-partdb-part/`: Agent skill that creates components in Part-DB through its REST API, with the helper `partdb_api.py`. `.claude/skills/` contains the pointer for Claude Code. The server address and the API token are only read from the environment or from the file `.partdb.env` in the repository root, which is ignored by Git. Never write them into a tracked file
- `Scripts/check-library.py`: Checks the symbols and footprints against [Library Standard.md](Library%20Standard.md)
- `GitHub/`: Third-party Git submodules. Don't edit them

## Conventions

- KiCad 10.0 or later only. Don't add compatibility code for older KiCad versions. KiBot runs in `ghcr.io/inti-cmnb/kicad10_auto_full:latest`
- Keep these pairs in sync and never change only one side:
  - `init-project.sh`, `init-project.ps1` and `kicad_project_init.py` of the project initialization plugin
  - Each GitHub Actions workflow and its GitLab CI pipeline
- Versions are SemVer: development branches `x.y.z_Dev`, release tags `x.y.z` without `v` prefix
- KiBot variants: `DRAFT`, `PRELIMINARY` (set by the `create-dev-branch` skill), `CHECKED` (set by the `create-release` skill), `RELEASED` (tag pushes)
- `CHANGELOG.md` format, validated by the changelog pipelines:

  ```markdown
  ## [Unreleased]

  **Added:**

  - New feature (#12)

  **Fixed:**

  - Bug fix (#13)
  ```

  Allowed sections: `**Added:**`, `**Changed:**`, `**Fixed:**`, `**Removed:**`. Every entry starts with `- ` and references an issue

## Symbols and Footprints

- Follow [Library Standard.md](Library%20Standard.md) when creating or changing a symbol, footprint or 3D model
- Place the supply pins (top) and the GND pins including the exposed pad (bottom) of a symbol symmetrically around the Y axis,
  each row on its own: one pin at x = 0, two pins at x = -1.27 mm and x = 1.27 mm (half of the 2.54 mm grid), three pins at
  x = -2.54 mm, 0 and 2.54 mm. Example: GND and EP of `Texas Instruments:BQ25172`
- Symbols of ICs: Place the Reference (`IC?`) above the upper left corner of the body and the Value below the lower left corner,
  both left-aligned at the left edge of the body. The Value must not cover pins or pin numbers, make the body wider if it does
- Run `python3 Scripts/check-library.py` afterwards. It must not report new errors. Check its warnings against the
  datasheet of the part
- The component type (`attr`) of a footprint must match its part: `through_hole` for leaded parts, `smd` for surface mount parts.
  A wrong type puts the part into the wrong assembly data (position file, ODB++): a leaded part marked `smd` is neither placed
  by the SMD line nor by the THT assembly. The DRC check `footprint_type_mismatch` is set to `warning` in the template. The
  `Hardware / Check` pipeline of the template (`scripts/python/check-hardware.py`) runs the
  same check for the footprints of the generated projects.
  Legitimate `smd` parts with plated holes: thermal vias in an exposed pad and plated retention pegs or shield tabs of SMD connectors.
  Non-plated holes (`np_thru_hole`, e.g. locating pegs) don't make a part `through_hole`. Exception: press-fit parts
  without copper pads (e.g. light pipes `Bivar.pretty/SLP3-*`) only have non-plated holes and are `through_hole`, they are inserted like leaded parts. A footprint without any pads is broken, unless it is a dummy footprint
  (`*-Dummy`, e.g. `Hirose.pretty/DF40C100DS04V51-Dummy`): it places a part on the pads of another footprint (e.g. the board
  connectors on the pads of a module), so the part is in the BoM and the position file. Keep its type `smd` and add it to
  `ignore_type` / `HW_CHECK_IGNORE_TYPE` of the `Hardware / Check` pipelines of the project
- All test points (`TP*`) of a project use the same settings. Check them after adding or copying a test point:
  - Symbol `Connector:TestPoint`, footprint `Testpoints_Kampi:TestPoint_Pad_1.0x1.0mm`
  - Schematic: Reference and Value visible with the text size 1.27 mm. The Value is `~`, not empty
  - Excluded from the BoM and from the position files, in the schematic and in the layout, and not marked as DNP
  - No `config` field: a test point with an assembly option lets KiBot crash in the assembly document (`pop from empty list`)
  - Layout: Reference visible on `F.Silkscreen` with the text size 0.8 mm and the thickness 0.12 mm, Value hidden on `F.Fab`
- KiBot groups the components of the BoM by `Value` and `manf#`, an empty `manf#` matches every other one. Two different parts with
  the same Value end up in one row with the order data of only one of them (e.g. a LoRa module `LoRa` as second LED `LoRa`).
  The BoM check of the PCB pipeline only compares the references and doesn't find this. Check it after adding or renaming a component:
  - Every component in the BoM has `manf`, `manf#` and, if Mouser sells it, `mouser#`. This also applies to components without a
    footprint, e.g. modules, antennas and screws with `assembly` = `Enclosed`
  - The Value of a module or an IC is its type (`RAK5146-220`), not its function (`LoRa`). Only LEDs, connectors, switches and
    jumpers use their function as Value, because it is the label on the silkscreen
  - A component without `manf#` (order data not known yet) needs a Value that no other component uses
  - Copy `mouser#` from the product page, don't build it from the prefix and the `manf#`: `08055A180JAT2A` is `581-08055A180J`
- After fixing a footprint, update it in the boards that use it (`Update Footprints from Library`)

## Documentation

- Update [README.md](README.md) for every user-facing change of the init scripts, the template, the pipelines, the secrets or the skill
- English only, no emojis

## Commits

- Conventional commits: `feat:`, `fix:`, `docs:`, `refactor:`
- Commit both sides of a synced pair together
