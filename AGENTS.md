# Project Guidelines

KiCad library (symbols, footprints, 3D models, design blocks) with a project template and init scripts that create new KiCad projects from it. User documentation is in [README.md](README.md), the development workflow in [KiCad Workflow.md](KiCad%20Workflow.md). Link to them instead of repeating their content.

This file is the single source of the project guidelines for all AI coding agents. Tool-specific files only point to it:
[.github/copilot-instructions.md](.github/copilot-instructions.md) (GitHub Copilot) and [CLAUDE.md](CLAUDE.md) (Claude Code).
Change the guidelines here, not in those files.

## Scoped Rules

Read the matching rule file completely before changing a file in its scope. GitHub Copilot applies these files
automatically through their `applyTo` front matter, all other agents must open them themselves.

| Scope | Rule file |
| ----- | --------- |
| `Scripts/**` (init scripts) | [.github/instructions/init-scripts.instructions.md](.github/instructions/init-scripts.instructions.md) |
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
  - `scripts/`: Helper scripts of the generated projects (changelog, format)
- `Plugins/KiCad-Project-Initialization-Plugin/` (Git submodule, own repository): KiCad action plugin that creates projects from the template like the init scripts. `kicad_project_init.py` must create the same files as `init-project.sh`. Its template is the submodule `__Project__`
- `.github/skills/create-partdb-part/`: Agent skill that creates components in Part-DB through its REST API, with the helper `partdb_api.py`. `.claude/skills/` contains the pointer for Claude Code. The server address and the API token are only read from the environment or from the file `.partdb.env` in the repository root, which is ignored by Git. Never write them into a tracked file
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

## Footprints

- The component type (`attr`) of a footprint must match its part: `through_hole` for leaded parts, `smd` for surface mount parts.
  A wrong type puts the part into the wrong assembly data (position file, ODB++): a leaded part marked `smd` is neither placed
  by the SMD line nor by the THT assembly. The DRC check `footprint_type_mismatch` is set to `ignore` in the template, so
  KiCad doesn't report it
- Run this check after creating or changing a footprint in `Footprints/`:

  ```sh
  python -I -c "
  import glob, re
  for f in sorted(glob.glob('Footprints/*.pretty/*.kicad_mod')):
      t = open(f, encoding='utf-8').read()
      a = re.search(r'^\s*\(attr ([a-z_]+)', t, re.M)
      a = a.group(1) if a else 'none'
      th = bool(re.search(r'\(pad \"[^\"]*\" thru_hole', t))
      if (a == 'smd' and th) or (a == 'through_hole' and not th):
          print(a, f)
  "
  ```

  It lists every footprint with `smd` and plated through-hole pads, and every footprint with `through_hole` and no plated
  through-hole pads. The `Hardware / Check` pipeline of the template (`scripts/python/check-hardware.py`) runs the
  same check for the footprints of the generated projects. Check each hit against the datasheet of the part.
  Legitimate hits: thermal vias in an exposed pad and plated retention pegs or shield tabs of SMD connectors.
  Non-plated holes (`np_thru_hole`, e.g. locating pegs) don't make a part `through_hole`. A hit without any pads is a broken footprint, unless it is a dummy footprint
  (`*-Dummy`, e.g. `Hirose.pretty/DF40C100DS04V51-Dummy`): it places a part on the pads of another footprint (e.g. the board
  connectors on the pads of a module), so the part is in the BoM and the position file. Keep its type `smd` and add it to
  `ignore_type` / `HW_CHECK_IGNORE_TYPE` of the `Hardware / Check` pipelines of the project. Fix the others in the footprint, then update the
  footprint in the boards that use it (`Update Footprints from Library`)

## Documentation

- Update [README.md](README.md) for every user-facing change of the init scripts, the template, the pipelines, the secrets or the skill
- English only, no emojis

## Commits

- Conventional commits: `feat:`, `fix:`, `docs:`, `refactor:`
- Commit both sides of a synced pair together
