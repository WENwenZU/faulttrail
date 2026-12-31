// The build rejects a broken index. A browser with a partially updated copy
// can still use the unambiguous entries and import local files.
const hasText = value => typeof value === "string" && value.trim().length > 0;
const sessionPath = /^(?:\.\/)?fixtures\/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*\.session$/;
const manifestPath = /^(?:\.\/)?fixtures\/[a-zA-Z0-9_-][a-zA-Z0-9_.-]*\.seal\.json$/;

function validEntry(entry) {
  if (!hasText(entry?.id) || entry.id !== entry.id.trim() || !hasText(entry.title)) return false;
  if (entry.description != null && typeof entry.description !== "string") return false;
  if (typeof entry.session_path !== "string" || !sessionPath.test(entry.session_path)) return false;
  if (entry.seal_path != null &&
      (typeof entry.seal_path !== "string" || !manifestPath.test(entry.seal_path))) return false;
  const anchor = entry.demo_expected_sha256;
  return anchor == null || anchor === "" ||
    (entry.seal_path != null && typeof anchor === "string" && /^[0-9a-f]{64}$/i.test(anchor));
}

export function usableFixtures(index) {
  if (index?.schema_version !== 1 || !Array.isArray(index.fixtures)) return [];
  const seen = new Set();
  const duplicates = new Set();
  for (const entry of index.fixtures) {
    if (!hasText(entry?.id)) continue;
    if (seen.has(entry.id)) duplicates.add(entry.id);
    seen.add(entry.id);
  }
  return index.fixtures.filter(entry => validEntry(entry) && !duplicates.has(entry.id));
}
