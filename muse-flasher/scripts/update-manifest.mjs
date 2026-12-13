import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const rootDir = path.resolve(__dirname, '..');
const firmwareDir = path.join(rootDir, 'public', 'firmware');
const manifestPath = path.join(firmwareDir, 'manifest.json');

// A build with CONFIG_GADGET_SDK_TOKEN set compiles the maker's token into the
// image, and everything under public/ is served to anyone. Refuse to publish it:
// the page sends each user's own token over USB after flashing instead.
const SDK_TOKEN_PATTERN = /mgst_[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]/;

function computeFileInfo(relativePath) {
  const fullPath = path.join(rootDir, 'public', relativePath.replace(/^\//, ''));
  const bytes = fs.readFileSync(fullPath);
  if (SDK_TOKEN_PATTERN.test(bytes.toString('latin1'))) {
    console.error(
      `${relativePath} has an SDK token compiled in. Rebuild it with CONFIG_GADGET_SDK_TOKEN empty; never publish it.`,
    );
    process.exit(1);
  }
  const sha256 = crypto.createHash('sha256').update(bytes).digest('hex');
  const md5 = crypto.createHash('md5').update(bytes).digest('hex');

  let appMagicOk = false;
  let version = '';
  let projectName = '';
  let compileTime = '';
  let compileDate = '';
  let idfVersion = '';
  let appElfSha256 = '';
  let hasSignatureBlock = false;
  let signingKeyDigest = '';

  if (bytes.length >= 288 && bytes[0] === 0xe9) {
    const descMagic = bytes.readUInt32LE(32);
    if (descMagic === 0xabcd5432) {
      appMagicOk = true;
      version = bytes.subarray(48, 80).toString('utf8').replace(/\0.*$/, '');
      projectName = bytes.subarray(80, 112).toString('utf8').replace(/\0.*$/, '');
      compileTime = bytes.subarray(112, 128).toString('utf8').replace(/\0.*$/, '');
      compileDate = bytes.subarray(128, 144).toString('utf8').replace(/\0.*$/, '');
      idfVersion = bytes.subarray(144, 176).toString('utf8').replace(/\0.*$/, '');
      appElfSha256 = bytes.subarray(176, 208).toString('hex');
    }
    // Secure Boot V2 block in the last 4 KB sector; the eFuse key digest is
    // SHA-256 over its key material (bytes 36..812).
    const sigOffset = bytes.length - 4096;
    if (bytes.length > 4096 && bytes[sigOffset] === 0xe7 && bytes[sigOffset + 1] === 0x02) {
      hasSignatureBlock = true;
      signingKeyDigest = crypto
        .createHash('sha256')
        .update(bytes.subarray(sigOffset + 36, sigOffset + 812))
        .digest('hex');
    }
  }

  return {
    size: bytes.length,
    sha256,
    md5,
    appMagicOk,
    version,
    projectName,
    compileTime,
    compileDate,
    idfVersion,
    appElfSha256,
    hasSignatureBlock,
    signingKeyDigest,
  };
}

// Derive the dated WG1200 release label ("1.0.0-20261213 · g011786c5") from the
// binary's esp_app_desc_t version ("1.0.0+g011786c5") and compileDate ("Dec 13 2026").
const MONTHS = {
  Jan: '01', Feb: '02', Mar: '03', Apr: '04', May: '05', Jun: '06',
  Jul: '07', Aug: '08', Sep: '09', Oct: '10', Nov: '11', Dec: '12',
};
function formatMuseReleaseVersion(version, compileDate) {
  if (!version) return undefined;
  const dateMatch = /^([A-Z][a-z]{2})\s+(\d{1,2})\s+(\d{4})$/.exec((compileDate || '').trim());
  const month = dateMatch ? MONTHS[dateMatch[1]] : undefined;
  if (!dateMatch || !month) return version;
  const yyyymmdd = `${dateMatch[3]}${month}${dateMatch[2].padStart(2, '0')}`;
  const [base, buildMeta] = version.split('+', 2);
  return buildMeta ? `${base}-${yyyymmdd} · ${buildMeta}` : `${base}-${yyyymmdd}`;
}

// Fields every signed app entry shares, read from the image itself.
function imageFields(info) {
  return {
    size: info.size,
    sha256: info.sha256,
    md5: info.md5,
    appElfSha256: info.appElfSha256,
    signingKeyDigest: info.signingKeyDigest,
  };
}

const museInfo = computeFileInfo('/firmware/muse/muse-gadget.bin');
const ptInfo = computeFileInfo('/firmware/muse/partition-table.bin');
const wxm096Info = computeFileInfo('/firmware/weatherxm/fw_release_0.9.6-g9c4b41b-signed.bin');

const signingKeys = new Set(
  [museInfo, wxm096Info].map((info) => info.signingKeyDigest),
);
if (signingKeys.size !== 1 || signingKeys.has('')) {
  console.warn(
    `WARNING: bundled WG1200 images are not all signed with one Secure Boot V2 key: ${[...signingKeys].join(', ')}`,
  );
}

const manifest = {
  schemaVersion: 3,
  targetDevice: 'WeatherXM WG1200 (ESP32-S3)',
  flashGeometry: {
    chip: 'ESP32-S3',
    flashSizeBytes: 16777216,
    ota0Address: '0x00420000',
    ota0SizeBytes: 4194304,
    ota1Address: '0x00820000',
    ota1SizeBytes: 4194304,
    otadataAddress: '0x00013000',
    otadataSizeBytes: 8192,
    factoryAddress: '0x00020000',
    factorySizeBytes: 4194304,
    partitionTableAddress: '0x0000C000',
    partitionTableSizeBytes: 3072,
    museNvsAddress: '0x00F21000',
    museNvsSizeBytes: 65536,
  },
  dualBootPartitionTable: {
    file: '/firmware/muse/partition-table.bin',
    size: ptInfo.size,
    sha256: ptInfo.sha256,
  },
  firmwares: {
    muse: {
      id: 'muse',
      name: 'Muse Gadget OS (WG1200 Dual-Boot)',
      shortName: 'Muse Gadget',
      tagline: 'Hatch Link + Companion BLE + Weather Station Touch UI',
      description:
        'Signed ESP32-S3 Muse Gadget firmware for the WeatherXM WG1200. Installs to ota_1 (0x820000) so your original WeatherXM firmware in ota_0 (0x420000) and factory (0x020000) remain untouched for instant 2-second switching.',
      version: museInfo.version || 'unknown',
      releaseVersion: formatMuseReleaseVersion(museInfo.version, museInfo.compileDate),
      projectName: museInfo.projectName || 'muse-gadget',
      idfVersion: museInfo.idfVersion || 'v5.4.1',
      compileDate: museInfo.compileDate || 'Apr 19 2026',
      compileTime: museInfo.compileTime || '17:58:02',
      file: '/firmware/muse/muse-gadget.bin',
      ...imageFields(museInfo),
      targetPartition: 'ota_1',
      targetOffset: 8519680,
      signed: museInfo.hasSignatureBlock,
      requiresDualBootPartitionTable: true,
      notes: [
        'Signed with WG1200 RSA-3072 Secure Boot V2 key',
        'Dedicated muse_nvs partition at 0xF21000 isolates Muse tokens & Wi-Fi from WeatherXM NVS',
        'Supports Home Link (provision_v2 ECDH P-256 + AES-256-GCM) and Companion BLE GATT',
        'Built-in touchscreen UI with 1-tap "Switch to WeatherXM" button',
      ],
    },
    weatherxm: {
      id: 'weatherxm',
      name: 'WeatherXM Official Firmware (Latest)',
      shortName: 'WeatherXM v0.9.6',
      tagline: 'Official WeatherXM M5 WG1200 Gateway Firmware',
      description:
        'Official factory-signed WeatherXM WG1200 station gateway firmware (v0.9.6). Installs to ota_0 (0x420000) and boots directly into WeatherXM while preserving Muse in ota_1.',
      version: wxm096Info.version || '0.9.6-g9c4b41b',
      projectName: wxm096Info.projectName || 'm5_gateway_production',
      idfVersion: wxm096Info.idfVersion || 'v6.0.1',
      compileDate: wxm096Info.compileDate || 'Dec 11 2026',
      compileTime: wxm096Info.compileTime || '21:21:00',
      file: '/firmware/weatherxm/fw_release_0.9.6-g9c4b41b-signed.bin',
      ...imageFields(wxm096Info),
      targetPartition: 'ota_0',
      targetOffset: 4325376,
      signed: wxm096Info.hasSignatureBlock,
      requiresDualBootPartitionTable: false,
      notes: [
        'Signed with WG1200 Secure Boot V2 key',
        'Preserves existing device identity, LoRa calibration, and Wi-Fi credentials',
        'Installs to ota_0 (0x420000) without touching Muse in ota_1 (0x820000)',
      ],
    },
  },
};

fs.writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + '\n', 'utf8');
console.log(`Updated ${manifestPath}`);
