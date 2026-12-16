# Library Standard

Rules for the symbols, footprints and 3D models of this library. New and changed parts must follow them.
The script [`Scripts/check-library.py`](Scripts/check-library.py) checks the rules that can be checked automatically:

```sh
python3 Scripts/check-library.py             # errors and the number of warnings
python3 Scripts/check-library.py --warnings  # also list the warnings
```

It exits with 1 when it finds an error. Errors break the rules below, warnings need a look at the datasheet
(e.g. exposed pads without symbol pin, retention pegs of SMD connectors).

## Libraries

- KiCad 10 file format. Convert older files with `kicad-cli sym upgrade <file>` and `kicad-cli fp upgrade <dir>`,
  or open and save them in KiCad
- The library nickname is the file name without `.kicad_sym` or the directory name without `.pretty`
- A nickname must not be the name of a KiCad library (e.g. `Package_SON`, `Module`, `Mechanical`). KiCad resolves a
  nickname to exactly one library: the own library hides the KiCad library with the same name, and its footprints
  can no longer be found or updated in the boards
- One library per manufacturer (`Texas Instruments`, `Wuerth`), generic packages in the package libraries
  (`Package_QFN`, `Package_DFN`, `Packages`, ...). Use the footprint of the KiCad libraries when it matches the
  datasheet, and only create an own footprint when it is missing or differs
- No backup files (`*.bak`) in the repository

## Symbols

### Fields

| Field | Content |
| ----- | ------- |
| `Reference` | Prefix from the table below, letters only, without number or `?` |
| `Value` | Part name, the same as the symbol name. Symbols for several variants may use the common name (e.g. `MAX32664` for `MAX32664-I2C-TQFN`) |
| `Footprint` | `Library:Footprint`. The link must resolve to an own or a KiCad footprint. Empty only for symbols without fixed package (e.g. mechanical parts) |
| `Datasheet` | URL of the datasheet, preferably from the manufacturer |
| `Description` | Short description: function, main values, interface, package |
| `ki_keywords`, `ki_fp_filters` | Optional: search keywords and footprint filter |

Order data is optional in the library, because Part-DB adds it when a part is placed. If a symbol contains it, use
only these field names, the KiBot outputs and KiCost read them (see
[`KICAD_SETTINGS.md`](Template-Project/hardware/KICAD_SETTINGS.md) of the template):

| Field | Content |
| ----- | ------- |
| `manf`, `manf#` | Manufacturer and manufacturer part number |
| `mouser#`, `tme#` | Order number at Mouser or TME |
| `alt_manf`, `alt_manf#` | Second source |
| `Config`, `assembly` | Assembly variants and loose supplied parts, set in the project, not in the library |

No other fields (no `Mfr.`, `Mfr. No.`, `Distributor`, `Order Number`, `Height`, ...). Field values have no leading
or trailing spaces.

### Reference Prefixes

| Prefix | Part |
| ------ | ---- |
| `IC` | Integrated circuits, also regulators, sensors, ESD arrays in IC packages |
| `M` | Modules (radio modules, SoMs, dev boards, power modules on the board) |
| `Q` | Transistors and MOSFETs |
| `D` | Diodes, TVS and ESD diodes |
| `LED` | LEDs and LED arrays |
| `X` | Connectors and debug connectors |
| `S` | Switches and buttons |
| `JP` | Jumpers |
| `MK` | Microphones |
| `DIS` | Displays |
| `SS` | Seven segment displays |
| `PS` | Power supplies (AC/DC and DC/DC converters as single part) |
| `RN` | Resistor networks |
| `RC` | RC snubbers |
| `H` | Mechanical parts: mounting holes, screws, spacers |
| `MP` | Other mechanical parts (e.g. light pipes) |

The passive parts (`R`, `C`, `L`, `FB`, `Y`) and the generic parts come from the KiCad libraries or Part-DB and keep
their prefixes there.

### Graphics and Pins

- Pins on the 2.54 mm grid, at least on the 1.27 mm grid, so the wires of the schematic connect
- Pin length 2.54 mm. 5.08 mm for long pin numbers, e.g. BGA balls
- Every pad of the footprint has a pin with the same number. This includes the exposed pad when it is connected
  electrically (e.g. GND or a thermal pad that must be connected). Unconnected mechanical pads may be omitted, they are
  numbered `MP1`, `MP2`, ... in the footprint
- NC and DNC pins of the part get a hidden `no_connect` pin, so every pad of the footprint has a pin
- Several pins with the same number in one unit are allowed for stacked pins only: one visible pin, the others hidden
  on the same position
- Pin types: `power_in` for supplies, `passive` for GND of passive parts, `no_connect` for NC pins
- The pins are grouped by function (supply top, GND bottom, inputs left, outputs right)

## Footprints

### Names and Texts

- The footprint name is the file name
- `Reference` on `F.SilkS`
- `Value` on `F.Fab` with the footprint name as text
- A text `${REFERENCE}` on `F.Fab`
- `descr` with the part, the package and the datasheet link. `tags` with search words

### Layers

- Courtyard on `F.CrtYd` around the pads and the body
- Body outline on `F.Fab` with a marking for pin 1
- Outline and pin 1 marking on `F.SilkS`, not on pads
- Every copper pad has a solder mask opening

### Component Type

The component type (`attr`) must match the part:

- `smd` for surface mount parts. Plated holes are allowed as thermal vias with the number of an SMD pad and as
  retention pegs or shield tabs of SMD connectors
- `through_hole` for leaded parts and for press-fit parts without copper pads (e.g. light pipes), whose footprint only
  has non-plated holes
- No type, but `exclude_from_bom` and `exclude_from_pos_files`, for patterns on the board without part (antennas,
  test points, sensor patterns)
- A footprint that only places a part on the pads of another footprint (e.g. board connectors on the pads of a
  module) is called `*-Dummy`, has no pads and the type `smd`

A wrong type puts the part into the wrong assembly data (position file, ODB++). See also the footprint rules in
[AGENTS.md](AGENTS.md#symbols-and-footprints).

### Solder Paste

- No local solder paste margin `0` on pads or footprints, it overrides the reduction in the board setup of the
  project. Negative values are allowed where the datasheet requires less paste
- An exposed pad has no paste on the pad itself, but paste-only pads (pad without number, layer `F.Paste`, shape
  `roundrect` with ratio 0.25) with about 60 % of the pad area: one smaller window for small pads, a grid of windows
  (2 x 2, 2 x 3, 3 x 3) for larger pads. The windows don't cover thermal vias

### 3D Models

- One model per footprint, as STEP file
- Path `${KICAD_LIBRARY}/3D/<Manufacturer>/<Model>.stp` for own models or `${KICAD10_3DMODEL_DIR}/<Library>.3dshapes/<Model>.step`
  for the models shipped with KiCad. No other variables (`${KISYS3DMOD}`, `:KICAD_LIBRARY:`) and no `.wrl` files of
  the KiCad libraries, KiCad 10 only ships STEP files
- Offset and rotation so that the model sits on the pads in the 3D viewer
