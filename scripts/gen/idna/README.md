# IDNA and NFC table generators

These scripts generated `Data/idna_data.mbt` (the UTS #46 mapping and NFC tables; it was `Http/url_idna_data.mbt` until wave 4, when the IDNA code moved to `Data` so that `Net` and `Http` share it) and the IDNA/NFC oracle test data. The NFC rows are in `Data/idna_nfc_wbtest.mbt`. The domain-to-ASCII oracle rows stay in `Http/url_idna_oracle_data_test.mbt`.

- `gen_idna.mjs` builds the compact tables from Unicode 17 data: `IdnaMappingTable.txt`, `UnicodeData.txt`, `CompositionExclusions.txt`, `DerivedJoiningType.txt` and `DerivedBidiClass.txt`.
- `idna_emit_final.mjs` emits the oracle rows. They are compared with Node's `url.domainToASCII` and come from WPT `toascii.json`, WPT `IdnaTestV2.json` and Unicode `IdnaTestV2.txt`; the deliberate differences from Node are listed in the data.
- `nfc_emit.mjs` emits rows from Unicode `NormalizationTest.txt`.

The scripts read inputs from `/tmp/w3-dl/` and `/tmp/w3-oracle/`, as they did when they were first run. Download the Unicode 17 UCD and IDNA files and the WPT JSON files into those directories, or edit the constants at the top of each script, before you regenerate.
