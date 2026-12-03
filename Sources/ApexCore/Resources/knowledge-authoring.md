# Writing a definition pack for OBDVektor

A definition pack is a JSON file that tells OBDVektor which records a control module offers and how to turn their bytes into values. Packs are data. OBDVektor never runs code from a pack.

Put user packs in `~/Library/Application Support/Vector/Definitions`. A file there is always treated as unverified. A Torque Pro extended-PID list saved there as `.csv` is converted on load.

## File layout

```json
{
  "id": "my-car",
  "name": "My car 2021",
  "version": 1,
  "verified": false,
  "vehicleSpecific": true,
  "source": "Where every number came from.",
  "modules": [
    {
      "id": "bms",
      "name": { "en": "Battery management", "de": "Batteriemanagement" },
      "request": "07E4",
      "response": "07EC",
      "doip": "4013",
      "parameters": [],
      "actuators": [],
      "routines": [],
      "codings": [],
      "security": { "level": 3, "algorithm": "add", "constant": "0000" }
    }
  ]
}
```

- `id`: letters, digits, `-` and `.` only. It must be unique among loaded packs.
- `request` / `response`: 11-bit CAN identifiers as four hex digits, both within 0700–07FF, request never 07DF. Omit both for a module entry that applies to every module.
- `doip`: the 16-bit logical address for Ethernet connections. Optional.
- `vehicleSpecific`: `true` keeps the pack switched off until the user enables it.

## Parameters (reads)

```json
{ "id": "voltage", "name": { "en": "Battery voltage" }, "did": "0101",
  "offset": 12, "length": 2, "signed": false, "scale": 0.1, "bias": 0, "unit": "V", "decimals": 1 }
```

- `did`: two bytes are read with UDS service 0x22. One byte is read with KWP2000 service 0x21.
- `offset`: first byte of the value, counted from the first byte **after** the echoed service and identifier. Default 0.
- `length`: 1 to 4 bytes, read big-endian. Default 1.
- `littleEndian`: `true` reads those bytes least significant first.
- `bitOffset` / `bitLength`: take `bitLength` bits out of the assembled number, starting `bitOffset` bits above its least significant bit. Omit both to use every bit.
- `signed`: two's complement over the bits used.
- value = raw × `scale` + `bias`. Defaults 1 and 0.
- `values`: labels for discrete states, keyed by the raw integer as decimal text, for example `{ "0": { "en": "Off" }, "1": { "en": "On" } }`.
- `expectedMin` / `expectedMax`: the plausible range, used when a definition is validated.
- `"text": true` shows the record as printable text, or as hex bytes when it is not printable. Use it for records that are identified but not decoded yet.

Several parameters may share one `did`. OBDVektor requests each record once per refresh.

What cannot be expressed: values wider than four bytes, values split across non-adjacent bytes, values computed from two records.

### Converting from other notations

| Source notation | OBDVektor |
| --- | --- |
| Torque `A`, `B`, … `Z`, `AA` | offset 0, 1, … 25, 26 |
| Torque `((A*256)+B)/10` | `offset` 0, `length` 2, `scale` 0.1 |
| Torque `(Signed(K)*256+L)/10` | `offset` 10, `length` 2, `signed` true, `scale` 0.1 |
| Torque `A-40` | `offset` 0, `length` 1, `bias` -40 |
| OVMS `CAN_BYTE(n)` in `mlframe == k`, service 22 | `offset` 3 + 7 × (k − 1) + n |
| OVMS `CAN_BYTE(n)` in `mlframe == k`, service 21 | `offset` 4 + 7 × (k − 1) + n |
| OVMS `get_uint_buff_be<N>(data, o, v)` | `offset` o, `length` N |
| `(raw − c) × s` | `scale` s, `bias` −c × s |
| Torque `{A:3}` | `offset` 0, `length` 1, `bitOffset` 3, `bitLength` 1 |
| OBDb `bix` b, `len` n (bits counted from the most significant bit of byte 0) | `offset` ⌊b/8⌋, `length` = bytes spanned, `bitOffset` = length×8 − (b mod 8) − n, `bitLength` n |
| OBDb `blsb` on whole bytes | `littleEndian` true |
| OBDb `map` | `values` |

## Evidence a parameter needs

Add a parameter only when all of these hold:

1. The module answers the record positively on the car, with at least `offset + length` bytes.
2. The decoded value is plausible at rest (a 12 V system reads 11–15 V, coolant is near ambient when cold).
3. It moves the right way under a known stimulus, or tracks a reference signal such as the OBD-II value or the same quantity read from another module.
4. Scale and bias come from two or more known points, or from a source that names them.

Record the origin of each number in `source`. If a value is only identified and not decoded, keep it as `"text": true`.

## Actions (writes)

Actuator tests, routines, coding and security access change the vehicle. They cannot be found by probing and must come from a source that names them for the exact module and software version.

```json
"actuators": [ { "id": "fan", "name": { "en": "Radiator fan" }, "did": "1234", "state": "01", "seconds": 10,
                 "note": { "en": "Runs the fan at low speed." } } ],
"routines":  [ { "id": "service", "name": { "en": "Service reset" }, "rid": "0203", "parameters": "", "results": true,
                 "extendedSession": true, "security": false, "note": { "en": "What it changes." } } ],
"codings":   [ { "id": "coding", "name": { "en": "Coding" }, "did": "0600", "security": false } ]
```

- Actuator: OBDVektor opens the extended session, sends `2F did 03 state`, keeps the session alive for `seconds` (1–30), then sends `2F did 00` and returns to the default session.
- Routine: `31 01 rid parameters`, then `31 03 rid` when `results` is true.
- Coding: OBDVektor reads the record, saves it, writes the new value of the same length with `2E`, and reads it back.
- Security: `algorithm` is `add` (key = seed + constant) or `xor`. Other algorithms are not supported.

Each action needs the matching access level, the user's confirmation, and "Allow unverified definitions" for user packs.

## Requests OBDVektor will never send

Flashing (0x34–0x37), memory access (0x23, 0x3D), the programming session (10 02), communication control (0x28), DTC setting control (0x85), and any CAN identifier outside 0700–07FF.
