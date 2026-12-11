import { spawnSync } from "node:child_process";

// Every exception here is a build-time dependency of Expo's own CLI with no
// patched release, and none of it reaches the app bundle. Keep the list narrow:
// any other advisory, including a new one against these same packages, must
// still fail CI. Remove an entry as soon as Expo ships the fix.
const allowedAdvisories = new Set([
  // braces <=3.0.3: stack exhaustion on deeply nested brace patterns. Reached
  // only through @expo/cli -> @expo/metro-file-map -> micromatch, which expands
  // the project's own file globs at build time. 3.0.3 is the latest release.
  "https://github.com/advisories/GHSA-vfj7-8cjw-p6xm",
  // node-forge <=1.4.0: RSA PKCS#1 v1.5 signatures accept extra nested
  // DigestAlgorithm elements. Reached only through @expo/cli and
  // @expo/code-signing-certificates, for expo-updates code signing, which this
  // app does not use. 1.4.0 is the latest release.
  "https://github.com/advisories/GHSA-86w9-cpqp-85rv",
  // zod <4.6.6: an array schema without a length limit collects an issue per
  // failing element, so a huge array exhausts memory. Reached only through
  // @expo/cli, which validates the project's own config at build time and
  // still requires zod ^3.25.76 in its latest release; 3.x has no fix.
  "https://github.com/advisories/GHSA-mrhx-c7xc-m3w5",
  // deepmerge <=4.3.1: prototype poisoning in mergeObject(). Reached only through @expo/config, which merges the app config at build time. 4.3.1 is the latest release.
  "https://github.com/advisories/GHSA-gcqx-w48m-w2h4",
  // glob >=9.0.0 <=14.0.1: an AbortSignal does not stop a walk already
  // under way. Reached only through @expo/cli, @expo/config,
  // @expo/config-plugins, @expo/fingerprint and @expo/metro-config, which glob
  // the project's own files at build time, never with a signal. The fix is in
  // 14.0.2, and every one of them, in SDK 58's latest releases, requires ^13.
  "https://github.com/advisories/GHSA-3g3m-2fjr-6pw4",
  // minimatch <11.0.1: denial of service when a crafted pattern expands into
  // many globparts. Reached only through glob 13 and @expo/fingerprint, which
  // match the project's own patterns at build time; both require ^10.2.2 in
  // their latest releases, and the fix is in 11.0.1.
  "https://github.com/advisories/GHSA-g3hv-75wg-m249",
  // minimatch >=7.4.0 <=11.0.7: minimatch.escape() output can match more or
  // less than the literal input. Reached only through @expo/fingerprint, which
  // matches the project's own ignore paths at build time and never calls
  // escape(). Its latest release (0.22.0) requires ^10.2.6, and the fix is in
  // 11.0.8.
  "https://github.com/advisories/GHSA-c859-jr93-m5j4",
  // css-what <8.1.0: selector delimiter re-emission and deep-nesting stack
  // overflow. Reached only through react-native-svg -> css-select ^5.1.0
  // (used by SvgCss/SvgCssUri, which this app does not import or call). Even
  // react-native-svg's latest 15.x release still requires css-select ^5.1.0,
  // while the fix is in css-what 8.1.0 (css-select 7.x).
  "https://github.com/advisories/GHSA-4x64-245j-54h4",
  "https://github.com/advisories/GHSA-2xp8-p559-r942",
  "https://github.com/advisories/GHSA-9j36-46c5-8qff",
]);

const audit = spawnSync("npm", ["audit", "--omit=dev", "--json"], {
  encoding: "utf8",
  maxBuffer: 16 * 1024 * 1024,
});
if (audit.error) throw audit.error;

let report;
try {
  report = JSON.parse(audit.stdout);
} catch {
  process.stderr.write(audit.stderr || audit.stdout || "npm audit returned no JSON\n");
  process.exit(1);
}

const vulnerabilities = report.vulnerabilities ?? {};
const memo = new Map();
function isAllowed(name, visiting = new Set()) {
  if (memo.has(name)) return memo.get(name);
  if (visiting.has(name)) return true;
  const vulnerability = vulnerabilities[name];
  if (!vulnerability || !Array.isArray(vulnerability.via)) return false;
  const next = new Set(visiting).add(name);
  const allowed = vulnerability.via.length > 0 && vulnerability.via.every((via) =>
    typeof via === "string"
      ? isAllowed(via, next)
      : typeof via?.url === "string" && allowedAdvisories.has(via.url),
  );
  memo.set(name, allowed);
  return allowed;
}

const blocked = Object.keys(vulnerabilities).filter((name) => !isAllowed(name));
if (blocked.length > 0) {
  console.error(`npm audit found unapproved vulnerabilities: ${blocked.join(", ")}`);
  process.exit(1);
}
if (Object.keys(vulnerabilities).length > 0) {
  console.log("npm audit: only the documented Expo build-tool advisories remain");
} else {
  console.log("npm audit: no vulnerabilities found");
}
