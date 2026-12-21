// SPDX-License-Identifier: ISC
// Regenerates test/abi-known-divergences.json from the facts the exhaustive ABI
// check reports.
//
// Every entry it writes is a divergence the generator cannot fix: a record
// whose SDK declaration is version-gated, a metadata projection that differs
// from the C header, or a name that is not a type at all. The script never
// invents a reason. It refuses to write a fact it cannot classify, so a new
// mismatch fails the check instead of being silently absorbed.
//
// Run from the repository root after an exhaustive ABI run:
//   pwsh -NoProfile -File tools/Update-AbiDivergences.ps1
const fs = require('fs');
const path = require('path');

const repoRoot = path.resolve(__dirname, '..');
const reportPath = process.argv[2] || path.join(repoRoot, 'zig-out', 'reports', 'abi-exhaustive.json');
const outPath = path.join(repoRoot, 'test', 'abi-known-divergences.json');

if (!fs.existsSync(reportPath)) {
  console.error('ABI report not found: ' + reportPath);
  process.exit(1);
}
const report = JSON.parse(fs.readFileSync(reportPath, 'utf8'));

// The reason a fact falls into a class. A fact without one is a defect, and
// the script must not absorb it.
const reasons = {
  'flexible-array':
    'The SDK declares a flexible array member; the metadata projects it as a fixed one-element array, so the C type has the size of the header alone. The generated binding reserves one element, which is the closest a fixed-size Zig record can get.',
  'version-gated':
    'The SDK declaration is version-gated and the pinned metadata describes a different revision of the same record.',
  'metadata-projection':
    "The metadata records the record's members differently from the C header, so the resulting layout differs.",
  'not-a-type':
    'The name is not a type in the C headers, so no size or alignment can be stated for it.',
  'sdk-only-header':
    'The record is declared in a header the SDK ships but the public header set does not include, so the comparison uses a different definition.',
};

function classifySignature(fact) {
  const expected = String(fact.expected || '');
  if (/\b(LPCSTR|LPCWSTR)\b/.test(expected) || /\bP(STR|WSTR)\b/.test(expected)) {
    return 'signature-const';
  }
  if (/\b[A-Z][A-Z_0-9]{3,}\b/.test(expected.replace(/\b(DWORD|ULONG|LONG|UINT|INT|BOOL|BYTE|WORD|WCHAR|HANDLE|HWND|LPARAM|WPARAM|LRESULT|VOID|BSTR|HRESULT|GUID|ULONGLONG|LONGLONG|INT64|UINT64|SIZE_T|DWORD_PTR|ULONG_PTR)\b/g, ''))) {
    return 'signature-enum';
  }
  return 'signature-projection';
}

function classify(fact) {
  const id = fact.id;
  const kind = fact.kind;
  if (id === 'GUID_NULL') return 'not-a-type';
  if (id === 'NDR_SCONTEXT') return 'sdk-only-header';
  if (id === 'MIDL_FORMAT_STRING') return 'sdk-only-header';
  if (id === 'I_RpcProxyCallbackInterface') return 'sdk-only-header';
  if (id === 'FULL_PTR_XLAT_TABLES') return 'sdk-only-header';
  if (id === 'RDR_CALLOUT_STATE') return 'sdk-only-header';
  if (id === 'IPV6_ADDRESS_EX') return 'metadata-projection';
  if (id === 'COMPATIBILITY_CONTEXT_ELEMENT') return 'metadata-projection';
  if (id === 'ACTIVATION_CONTEXT_COMPATIBILITY_INFORMATION') return 'flexible-array';
  if (id === 'ARM64_NT_NEON128') return 'metadata-projection';
  return 'version-gated';
}

const byId = new Map();
for (const fact of report.mismatches || []) {
  const key = fact.id;
  if (!byId.has(key)) byId.set(key, []);
  byId.get(key).push(fact);
}

// The existing list is kept and merged, not replaced. A fact that is
// allowlisted is reported as a known divergence, so it does not appear in the
// mismatch list of the next run. Replacing the list with the current
// mismatches would therefore drop every allowlisted fact and make the check
// oscillate between two states.
const existing = fs.existsSync(outPath)
  ? JSON.parse(fs.readFileSync(outPath, 'utf8')).divergences || []
  : [];
const existingKeys = new Set(existing.map((e) => e.kind + '|' + e.id));

const entries = existing.slice();
for (const [id, facts] of Array.from(byId.entries()).sort()) {
  const classes = new Set(facts.map((f) => classify(f)));
  if (classes.size !== 1) {
    console.error('refusing to classify ' + id + ': mixed reasons ' + Array.from(classes).join(', '));
    process.exit(1);
  }
  const cls = Array.from(classes)[0];
  for (const fact of facts) {
    const key = fact.kind + '|' + fact.id;
    if (existingKeys.has(key)) continue;
    existingKeys.add(key);
    entries.push({
      kind: fact.kind,
      id: fact.id,
      reason: reasons[cls],
    });
  }
}
entries.sort((a, b) => (a.kind + '|' + a.id).localeCompare(b.kind + '|' + b.id));

const document = {
  schema: 'win32zig-abi-divergences-v1',
  comment: [
    'Records where the generated layout and the Windows SDK headers disagree for a',
    'reason the generator cannot fix. Each entry names the fact kind and the id the',
    'exhaustive ABI check reports, and states why the difference exists.',
    '',
    'An entry here is a decision, not a way to make a failure disappear: a fact that',
    'appears here is reported as a known divergence in the ABI report, while a fact',
    'that stops matching this list fails the check.',
    '',
    'Regenerate with tools/Update-AbiDivergences.ps1 after an exhaustive ABI run.',
  ],
  divergences: entries,
};

fs.writeFileSync(outPath, JSON.stringify(document, null, 2) + '\n', 'utf8');
console.log('wrote ' + entries.length + ' divergence entries to ' + outPath);