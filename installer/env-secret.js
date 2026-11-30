// Shared settings, kept in git safely: .env.enc holds the live DATABASE_URL
// (and the Discord webhook, if set) encrypted with AES-256-GCM under a
// passphrase (scrypt). The repo is public, so the file is useless without the
// passphrase -- share that privately (e.g. a Discord DM), never in the repo.
//
//   node installer/env-secret.js encrypt   # .env -> .env.enc (asks for a new passphrase)
//   node installer/env-secret.js decrypt   # .env.enc -> .env (asks for the passphrase)
//   node installer/env-secret.js check     # tests the DATABASE_URL in .env
//
// installer/setup.ps1 runs "decrypt" on a PC that has no .env yet.
// Set ENV_PASSPHRASE to skip the question (scripts).
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const readline = require('readline');

const ROOT = path.join(__dirname, '..');
const ENV_FILE = path.join(ROOT, '.env');
const ENC_FILE = path.join(ROOT, '.env.enc');
const SCRYPT = { N: 1 << 15, r: 8, p: 1, maxmem: 64 * 1024 * 1024 };
const SHARED_KEYS = ['DATABASE_URL', 'DISCORD_WEBHOOK_URL', 'LINK_SECRET'];
const FORMAT = 'feeds-ledger-env-v1';

function parseEnv(text) {
  const out = {};
  for (const line of String(text).split(/\r?\n/)) {
    const m = /^\s*([A-Z0-9_]+)\s*=\s*(.*)$/.exec(line);
    if (m) out[m[1]] = m[2].trim();
  }
  return out;
}

function deriveKey(passphrase, salt) {
  return crypto.scryptSync(passphrase.normalize('NFKC'), salt, 32, SCRYPT);
}

function encrypt(values, passphrase) {
  const salt = crypto.randomBytes(16);
  const iv = crypto.randomBytes(12);
  const cipher = crypto.createCipheriv('aes-256-gcm', deriveKey(passphrase, salt), iv);
  const data = Buffer.concat([cipher.update(JSON.stringify(values), 'utf8'), cipher.final()]);
  return {
    format: FORMAT,
    note: 'Encrypted settings for Feeds Ledger. Unlock with the shared passphrase: node installer/env-secret.js decrypt',
    keys: Object.keys(values),
    salt: salt.toString('base64'),
    iv: iv.toString('base64'),
    tag: cipher.getAuthTag().toString('base64'),
    data: data.toString('base64'),
  };
}

function decrypt(box, passphrase) {
  if (box.format !== FORMAT) throw new Error('unknown .env.enc format');
  const decipher = crypto.createDecipheriv(
    'aes-256-gcm',
    deriveKey(passphrase, Buffer.from(box.salt, 'base64')),
    Buffer.from(box.iv, 'base64'),
  );
  decipher.setAuthTag(Buffer.from(box.tag, 'base64'));
  try {
    return JSON.parse(Buffer.concat([decipher.update(Buffer.from(box.data, 'base64')), decipher.final()]).toString('utf8'));
  } catch {
    throw new Error('wrong passphrase');
  }
}

// Asks without echoing what's typed.
function askHidden(question) {
  if (process.env.ENV_PASSPHRASE) return Promise.resolve(process.env.ENV_PASSPHRASE);
  return new Promise((resolve) => {
    const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: true });
    rl._writeToOutput = (s) => {
      if (s.includes(question)) rl.output.write(s);
    };
    rl.question(question, (answer) => {
      rl.close();
      process.stdout.write('\n');
      resolve(answer.trim());
    });
  });
}

async function unlockShared() {
  const box = JSON.parse(fs.readFileSync(ENC_FILE, 'utf8'));
  for (let attempt = 1; attempt <= 3; attempt++) {
    const passphrase = await askHidden('    Passphrase (typing is hidden): ');
    try {
      return decrypt(box, passphrase);
    } catch (err) {
      if (process.env.ENV_PASSPHRASE || attempt === 3) throw err;
      console.log(`    Wrong passphrase -- try again (${attempt} of 3).`);
    }
  }
}

// Sets keys in .env, keeping every other line as it is.
function writeEnv(values) {
  const existing = fs.existsSync(ENV_FILE) ? fs.readFileSync(ENV_FILE, 'utf8') : '';
  const env = parseEnv(existing);
  let text = existing.replace(/\s*$/, '');
  for (const [k, v] of Object.entries(values)) {
    if (k in env) text = text.replace(new RegExp(`^\\s*${k}\\s*=.*$`, 'm'), () => `${k}=${v}`);
    else text += `${text ? '\n' : ''}${k}=${v}`;
  }
  fs.writeFileSync(ENV_FILE, `${text}\n`);
}

async function check() {
  const { DATABASE_URL } = parseEnv(fs.existsSync(ENV_FILE) ? fs.readFileSync(ENV_FILE, 'utf8') : '');
  if (!DATABASE_URL) throw new Error('.env has no DATABASE_URL');
  const { neon } = require(path.join(ROOT, 'node_modules', '@neondatabase', 'serverless'));
  const rows = await neon(DATABASE_URL)`select count(*)::int as n from information_schema.tables where table_schema = 'public'`;
  console.log(`Database answered (${rows[0].n} tables).`);
}

if (require.main === module) {
  (async () => {
    const cmd = process.argv[2];
    if (cmd === 'encrypt') {
      if (!fs.existsSync(ENV_FILE)) throw new Error('no .env to encrypt');
      const env = parseEnv(fs.readFileSync(ENV_FILE, 'utf8'));
      const keys = SHARED_KEYS.filter((k) => env[k]);
      if (!keys.includes('DATABASE_URL')) throw new Error('.env has no DATABASE_URL');
      const passphrase = await askHidden('New passphrase (12+ characters, typing is hidden): ');
      if (passphrase.length < 12) throw new Error('passphrase too short -- use 12+ characters');
      if (!process.env.ENV_PASSPHRASE && (await askHidden('Same passphrase again: ')) !== passphrase) {
        throw new Error('the two passphrases differ');
      }
      const values = Object.fromEntries(keys.map((k) => [k, env[k]]));
      fs.writeFileSync(ENC_FILE, `${JSON.stringify(encrypt(values, passphrase), null, 2)}\n`);
      console.log(`Wrote .env.enc with: ${keys.join(', ')}. Commit it; share the passphrase privately.`);
    } else if (cmd === 'decrypt') {
      const values = await unlockShared();
      writeEnv(values);
      console.log(`    Unlocked: ${Object.keys(values).join(', ')}`);
    } else if (cmd === 'check') {
      await check();
    } else {
      console.log('usage: node installer/env-secret.js encrypt | decrypt | check');
      process.exitCode = 1;
    }
  })().catch((err) => {
    console.error(`Error: ${err.message}`);
    process.exitCode = 1;
  });
}
