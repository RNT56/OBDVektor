# European catalog source snapshots

The ADEME / UTAC files are public French market specifications reused under the [Licence Ouverte / Open Licence](https://www.etalab.gouv.fr/licence-ouverte-open-licence). Original publisher values remain available in these snapshots. OBDVektor normalizes display casing and groups rows whose displayed specifications are identical.

- `ademe-2015-03.zip` contains ADEME edition 40, March 2015, obtained from the [official government dataset](https://www.data.gouv.fr/datasets/emissions-de-co2-et-de-polluants-des-vehicules-commercialises-en-france).
- `ademe-2026-11-15.csv.gz` contains the unmodified CSV from the [ADEME API](https://data.ademe.fr/data-fair/api/v1/datasets/ademe-car-labelling/raw), losslessly gzip-compressed. Its publisher-supplied update date, row count and original MD5 are recorded in the accompanying metadata JSON.

These dates identify market reference editions. A vehicle's model year and build date require separate evidence. OBDVektor excludes these entries from VIN model-year candidate matching.

The accompanying metadata records the publisher, license, snapshot date, row count and original file checksum. `publisherMetadataSHA256` identifies the complete metadata response from the publisher.
