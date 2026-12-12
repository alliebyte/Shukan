import { sign } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { setTimeout as delay } from 'node:timers/promises';

const {
  ASC_APP_ID: appId,
  ASC_TESTFLIGHT_GROUP_IDS: groupIds,
  ASC_KEY_ID: keyId,
  ASC_ISSUER_ID: issuerId,
  MARKETING_VERSION: version,
  BUILD_NUMBER: buildNumber,
} = process.env;
const keyPath = process.argv[2];

if (![appId, groupIds, keyId, issuerId, version, buildNumber, keyPath].every(Boolean)) {
  throw new Error('TestFlight group assignment requires an app ID, group IDs, credentials, and the uploaded version and build number.');
}

const privateKey = readFileSync(keyPath);
const groups = [...new Set(groupIds.split(',').map((id) => id.trim()).filter(Boolean))];
if (!groups.length) throw new Error('Configure at least one TestFlight group.');

function token() {
  const encode = (value) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const now = Math.floor(Date.now() / 1000);
  const header = encode({ alg: 'ES256', kid: keyId, typ: 'JWT' });
  const payload = encode({ iss: issuerId, iat: now, exp: now + 300, aud: 'appstoreconnect-v1' });
  const message = `${header}.${payload}`;
  const signature = sign('sha256', Buffer.from(message), {
    key: privateKey,
    dsaEncoding: 'ieee-p1363',
  });
  return `${message}.${signature.toString('base64url')}`;
}

class RetryableError extends Error {}

async function request(path, body) {
  const authorization = `Bearer ${token()}`;
  let response;
  let content;
  try {
    response = await fetch(`https://api.appstoreconnect.apple.com/v1/${path}`, {
      method: body ? 'POST' : 'GET',
      headers: { Authorization: authorization, 'Content-Type': 'application/json' },
      body: body && JSON.stringify(body),
      signal: AbortSignal.timeout(30_000),
    });
    content = await response.text();
  } catch (error) {
    throw new RetryableError('App Store Connect connection failed or timed out.', { cause: error });
  }
  if (response.status === 429 || response.status >= 500) {
    throw new RetryableError(`App Store Connect temporarily returned ${response.status}.`);
  }
  if (!response.ok) {
    const data = response.headers.get('content-type')?.includes('json') ? JSON.parse(content) : null;
    const detail = data?.errors?.map((error) => error.detail).join('; ');
    throw new Error(`App Store Connect returned ${response.status}${detail ? `: ${detail}` : ''}`);
  }
  if (response.status !== 204) return JSON.parse(content).data;
}

const filter = new URLSearchParams({
  'filter[app]': appId,
  'filter[preReleaseVersion.version]': version,
  'filter[preReleaseVersion.platform]': 'IOS',
  'filter[version]': buildNumber,
  'filter[expired]': 'false',
  limit: '2',
});

console.log(`Waiting for Shūkan ${version} (${buildNumber}) to finish processing.`);
const deadline = Date.now() + 30 * 60_000;
while (Date.now() < deadline) {
  try {
    const builds = await request(`builds?${filter}`);
    if (builds.length > 1) throw new Error('App Store Connect returned multiple matching builds.');
    const [build] = builds;
    if (build?.attributes.processingState === 'VALID') {
      const path = `builds/${build.id}/relationships/betaGroups`;
      const groupFilter = new URLSearchParams({
        'filter[builds]': build.id,
        'filter[id]': groups.join(','),
        limit: '200',
      });
      const assigned = await request(`betaGroups?${groupFilter}`);
      const missing = groups.filter((id) => !assigned.some((group) => group.id === id));
      if (missing.length) {
        await request(path, { data: missing.map((id) => ({ type: 'betaGroups', id })) });
      }
      console.log(`Assigned Shūkan ${version} (${buildNumber}) to its configured TestFlight groups.`);
      process.exit(0);
    }
    if (['FAILED', 'INVALID'].includes(build?.attributes.processingState)) {
      throw new Error(`Apple reported ${build.attributes.processingState} for the uploaded build.`);
    }
  } catch (error) {
    if (!(error instanceof RetryableError)) throw error;
    console.warn(`${error.message} Retrying group assignment.`);
  }
  await delay(30_000);
}
throw new Error(`Apple did not finish processing Shūkan ${version} (${buildNumber}) within 30 minutes.`);
