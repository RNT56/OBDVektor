# OBDVektor Portable

The serial diagnostics workspace is derived from OBDium 1.6.0 and includes its December 2 disconnect and VIN fixes. OBDium contributors and OBDVektor contributors release their respective application changes under the GNU General Public License, version 3. The modified source and its Cargo lockfile are included in this distribution. [OBDium source](https://github.com/provrb/obdium/tree/eb9e3a759e64ee7fdf4fdc720ddc4015b9aeed4b)

The fault database combines CC0 OBDex titles with the additional English identifiers from OBDium. The replay vehicle and the PID index come from OBDium. The offline VIN decoder uses NHTSA vPIC data and preserves upstream attribution. [OBDex](https://github.com/foerbsnavi/OBDex) · [NHTSA](https://vpic.nhtsa.dot.gov/)

The Portable expression evaluator is evalexpr 12.0.3, licensed under AGPL-3.0-only. Its license accompanies the application. Chart.js is supplied under the MIT license and Montserrat under the SIL Open Font License. The release includes a separate vendored source archive with the locked Rust dependencies, license inventory and Cargo checksums. [evalexpr 12.0.3](https://docs.rs/crate/evalexpr/12.0.3)
