# WinMD IR v2 schema

`ir-v2.schema.json` is the standalone JSON Schema draft 2020-12 contract for the
v2 IR directory. The schema root describes `manifest.json`; each JSON Lines
record in the sibling `records.jsonl` is validated independently against
`#/$defs/record`. It names the files and shapes but intentionally does not try
to express cross-file invariants such as row counts, RID order, unique handles,
or assembly/table count agreement. The Zig loader remains authoritative for
those semantic checks.

The contract was derived from `exporter/README.md`,
`exporter/WinmdExporter/Exporter.cs` (`WriteManifest`),
`AssemblyExporter.cs`, `TypeModel.cs`, `Values.cs`, `JsonUtil.cs`, and the strict
loader in `src/ir.zig`. Record alternatives are discriminator-specific and
reject unknown properties. For `MemberRef` and `StandAloneSig`, the schema uses
`if`/`then` to select the emitted signature shape. Type nodes and custom
attribute values are tagged unions represented by `oneOf`.

## Validation

From the repository root, run:

```powershell
pwsh -NoProfile -File tools/tests/Test-IrSchema.ps1
```

The PowerShell 7 script first parses the schema with `ConvertFrom-Json`, then
calls the bundled Python-standard-library subset validator on the golden
manifest and every nonblank line in the golden records file. No Python packages
are needed. It looks first for the configured DSH Python 3.12 runtime, then
`python`/`python3` on `PATH`, and reports a clear error if none is available.
Validation errors include the input and JSON path. Fixtures are in
`test/ir-fixtures/`.

## Version policy

IR v2 is the current exported contract (`schemaVersion: 2` and
`formatVersion: 2`). The Zig loader also accepts the legacy unversioned v1
format; that compatibility path is deliberately not included in this v2
schema. Any incompatible field, kind, or shape change must increment both
version fields and add a new versioned schema rather than silently broadening
this one. Compatible optional additions still require coordination because
`src/ir.zig` rejects unknown fields. Keep exporter output, Zig validation, this
schema, and golden fixtures synchronized in the same change.

The schema is a structural contract. The Zig loader additionally checks
semantic constraints that JSON Schema cannot conveniently enforce here, such
as table id matching `kind`, valid handle targets, nonzero/in-range RIDs,
record ordering, count consistency, and cross-record ranges.
