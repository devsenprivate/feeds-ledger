import bcrypt from 'bcryptjs';
import { sql, rawQuery } from './db';
import { codePrefix, formatCode } from './batch-code';

export const USER_SCOPED_TABLES = [
  'clients',
  'batches',
  'transactions',
  'expenses',
  'pig_sales',
  'feed_types',
  'feed_prices',
  'settings',
  'activity_logs',
  'backup_files',
];

let ensured = false;

// Idempotent — safe to call on every request. Creates the users table,
// seeds the joysussane account, adds user_id to every data table, and
// backfills existing rows to joysussane so old data keeps working.
export async function ensureUserSchema() {
  if (ensured) return;

  await sql`
    CREATE TABLE IF NOT EXISTS users (
      id            SERIAL PRIMARY KEY,
      username      VARCHAR(50) UNIQUE NOT NULL,
      password_hash TEXT NOT NULL,
      created_at    TIMESTAMPTZ DEFAULT NOW()
    )
  `;

  await sql`ALTER TABLE users ADD COLUMN IF NOT EXISTS is_admin BOOLEAN NOT NULL DEFAULT FALSE`;

  await ensureBaseTables();

  const [existingJoysussane] = await sql`SELECT id FROM users WHERE username = 'joysussane'`;
  let joysussaneId = existingJoysussane?.id as number | undefined;

  if (!joysussaneId) {
    const passwordHash = await bcrypt.hash('joysussane', 10);
    const [inserted] = await sql`
      INSERT INTO users (username, password_hash) VALUES ('joysussane', ${passwordHash})
      ON CONFLICT (username) DO NOTHING
      RETURNING id
    `;
    joysussaneId = inserted?.id;
    if (!joysussaneId) {
      const [row] = await sql`SELECT id FROM users WHERE username = 'joysussane'`;
      joysussaneId = row.id;
    }
  }

  const [existingAdmin] = await sql`SELECT id FROM users WHERE username = 'jorsenmejia'`;
  if (!existingAdmin) {
    const adminPasswordHash = await bcrypt.hash('Sen09493782884!', 10);
    await sql`
      INSERT INTO users (username, password_hash, is_admin) VALUES ('jorsenmejia', ${adminPasswordHash}, true)
      ON CONFLICT (username) DO NOTHING
    `;
  } else {
    await sql`UPDATE users SET is_admin = true WHERE id = ${existingAdmin.id}`;
  }

  for (const table of USER_SCOPED_TABLES) {
    await rawQuery(`ALTER TABLE ${table} ADD COLUMN IF NOT EXISTS user_id INTEGER REFERENCES users(id)`);
  }

  // settings' primary key was just (key) — widen it to (user_id, key)
  await sql`ALTER TABLE settings DROP CONSTRAINT IF EXISTS settings_pkey`;
  await sql`UPDATE settings SET user_id = ${joysussaneId} WHERE user_id IS NULL`;
  await sql`ALTER TABLE settings ADD CONSTRAINT settings_pkey PRIMARY KEY (user_id, key)`;

  for (const table of USER_SCOPED_TABLES) {
    if (table === 'settings') continue;
    await rawQuery(`UPDATE ${table} SET user_id = $1 WHERE user_id IS NULL`, [joysussaneId]);
  }

  // feed_types.name and batches.batch_number were globally UNIQUE — widen
  // both to be unique per-user instead, so two accounts can each have
  // their own "STARTER 50KLS" / batch "1" without colliding.
  await sql`ALTER TABLE feed_types DROP CONSTRAINT IF EXISTS feed_types_name_key`;
  await sql`ALTER TABLE feed_types DROP CONSTRAINT IF EXISTS feed_types_user_id_name_key`;
  await sql`ALTER TABLE feed_types ADD CONSTRAINT feed_types_user_id_name_key UNIQUE (user_id, name)`;

  await sql`ALTER TABLE batches DROP CONSTRAINT IF EXISTS batches_batch_number_key`;
  await sql`ALTER TABLE batches DROP CONSTRAINT IF EXISTS batches_user_id_batch_number_key`;
  await renumberBatchCodesOnce();
  await sql`ALTER TABLE batches ADD CONSTRAINT batches_user_id_batch_number_key UNIQUE (user_id, batch_number)`;

  ensured = true;
}

// Creates every data table so a brand-new, empty database works on first
// login (the user_id loop below ALTERs all of them). On an existing database
// these are no-ops. Seeds feed types/prices only when the DB was empty; the
// seeded rows have no user_id and get backfilled to joysussane like old data.
async function ensureBaseTables() {
  const [{ fresh }] = await sql`SELECT to_regclass('public.clients') IS NULL AS fresh`;

  await sql`
    CREATE TABLE IF NOT EXISTS clients (
      id                  SERIAL PRIMARY KEY,
      client_code         VARCHAR(20)   UNIQUE NOT NULL,
      name                VARCHAR(100)  NOT NULL,
      batch_number        VARCHAR(20)   DEFAULT '1',
      status              VARCHAR(20)   DEFAULT 'active' CHECK (status IN ('active', 'inactive')),
      heads               INTEGER       DEFAULT 0,
      allocation          DECIMAL(12,2) DEFAULT 0,
      date_of_hauling     DATE,
      date_of_application DATE,
      created_at          TIMESTAMPTZ   DEFAULT NOW(),
      updated_at          TIMESTAMPTZ   DEFAULT NOW()
    )
  `;
  await sql`
    CREATE TABLE IF NOT EXISTS batches (
      id           SERIAL PRIMARY KEY,
      batch_number VARCHAR(20)  NOT NULL,
      client_id    INTEGER      REFERENCES clients(id) ON DELETE CASCADE,
      batch_date   DATE         NOT NULL DEFAULT CURRENT_DATE,
      notes        TEXT         DEFAULT '',
      created_at   TIMESTAMPTZ  DEFAULT NOW()
    )
  `;
  await sql`
    CREATE TABLE IF NOT EXISTS transactions (
      id            SERIAL PRIMARY KEY,
      client_id     INTEGER       NOT NULL REFERENCES clients(id) ON DELETE CASCADE,
      batch_id      INTEGER       REFERENCES batches(id) ON DELETE SET NULL,
      date          DATE          NOT NULL,
      feed_type     VARCHAR(100)  DEFAULT '',
      bags          INTEGER       DEFAULT 0,
      debit         DECIMAL(12,2) DEFAULT 0,
      credit        DECIMAL(12,2) DEFAULT 0,
      notes         TEXT          DEFAULT '',
      sales_invoice VARCHAR(50)   DEFAULT '',
      created_at    TIMESTAMPTZ   DEFAULT NOW()
    )
  `;
  await sql`
    CREATE TABLE IF NOT EXISTS feed_types (
      id         SERIAL PRIMARY KEY,
      name       VARCHAR(100) NOT NULL,
      active     BOOLEAN DEFAULT true,
      created_at TIMESTAMPTZ DEFAULT NOW()
    )
  `;
  await sql`
    CREATE TABLE IF NOT EXISTS feed_prices (
      id                   SERIAL PRIMARY KEY,
      feed_type_id         INTEGER       NOT NULL REFERENCES feed_types(id) ON DELETE CASCADE,
      price_per_bag        DECIMAL(12,2) NOT NULL,
      delivery_fee_per_bag DECIMAL(12,2) NOT NULL DEFAULT 0,
      effective_date       DATE          NOT NULL,
      created_at           TIMESTAMPTZ   DEFAULT NOW(),
      UNIQUE (feed_type_id, effective_date)
    )
  `;
  await sql`
    CREATE TABLE IF NOT EXISTS settings (
      key   TEXT NOT NULL,
      value TEXT NOT NULL
    )
  `;
  await sql`
    CREATE TABLE IF NOT EXISTS expenses (
      id         SERIAL PRIMARY KEY,
      batch_id   INTEGER REFERENCES batches(id) ON DELETE CASCADE,
      item       VARCHAR(200) NOT NULL,
      quantity   DECIMAL(10,2) DEFAULT 1,
      price      DECIMAL(12,2) NOT NULL,
      created_at TIMESTAMPTZ DEFAULT NOW()
    )
  `;
  await sql`
    CREATE TABLE IF NOT EXISTS pig_sales (
      id           SERIAL PRIMARY KEY,
      batch_id     INTEGER REFERENCES batches(id) ON DELETE CASCADE,
      weight_kg    DECIMAL(8,2) NOT NULL,
      price_per_kg DECIMAL(10,2) NOT NULL DEFAULT 170,
      label        VARCHAR(200),
      created_at   TIMESTAMPTZ DEFAULT NOW()
    )
  `;
  await sql`
    CREATE TABLE IF NOT EXISTS activity_logs (
      id          SERIAL PRIMARY KEY,
      action      VARCHAR(20)  NOT NULL,
      entity_type VARCHAR(50)  NOT NULL,
      entity_id   INTEGER,
      description TEXT         NOT NULL,
      created_at  TIMESTAMPTZ  DEFAULT NOW()
    )
  `;
  await sql`
    CREATE TABLE IF NOT EXISTS backup_files (
      id         SERIAL PRIMARY KEY,
      filename   TEXT NOT NULL,
      created_at TIMESTAMPTZ DEFAULT NOW(),
      size_bytes INTEGER,
      data       JSONB NOT NULL
    )
  `;

  // Columns/constraints the individual routes add lazily. Doing them here
  // too means a restore into a fresh DB doesn't depend on which pages
  // happened to be opened first.
  await sql`ALTER TABLE clients ADD COLUMN IF NOT EXISTS date_of_hauling DATE`;
  await sql`ALTER TABLE clients ADD COLUMN IF NOT EXISTS date_of_application DATE`;
  await sql`ALTER TABLE clients ADD COLUMN IF NOT EXISTS notes TEXT`;
  await sql`ALTER TABLE clients ADD COLUMN IF NOT EXISTS is_updated BOOLEAN DEFAULT FALSE`;
  await sql`ALTER TABLE clients DROP CONSTRAINT IF EXISTS clients_status_check`;
  await sql`ALTER TABLE clients ADD CONSTRAINT clients_status_check CHECK (status IN ('active','inactive','paid','completed','on-going'))`;

  await sql`ALTER TABLE batches ADD COLUMN IF NOT EXISTS pig_price_per_kg DECIMAL(10,2) DEFAULT 170`;
  await sql`ALTER TABLE batches ADD COLUMN IF NOT EXISTS status VARCHAR(20) DEFAULT 'active'`;
  await sql`ALTER TABLE batches ADD COLUMN IF NOT EXISTS transaction_type VARCHAR(20) DEFAULT 'semi_dispersal'`;
  await sql`ALTER TABLE batches ADD COLUMN IF NOT EXISTS date_of_application DATE`;
  await sql`ALTER TABLE batches ADD COLUMN IF NOT EXISTS date_of_hauling DATE`;
  await sql`ALTER TABLE batches ADD COLUMN IF NOT EXISTS maturity_date DATE`;
  await sql`ALTER TABLE batches ADD COLUMN IF NOT EXISTS heads INTEGER`;
  await sql`ALTER TABLE batches ADD COLUMN IF NOT EXISTS allocation DECIMAL(12,2)`;
  await sql`ALTER TABLE batches DROP CONSTRAINT IF EXISTS batches_status_check`;
  await sql`ALTER TABLE batches ADD CONSTRAINT batches_status_check CHECK (status IN ('active','inactive','paid','completed','on-going'))`;
  await sql`ALTER TABLE batches DROP CONSTRAINT IF EXISTS batches_transaction_type_check`;
  await sql`ALTER TABLE batches ADD CONSTRAINT batches_transaction_type_check CHECK (transaction_type IN ('cash','semi_dispersal'))`;

  if (!fresh) return;

  await sql`INSERT INTO settings (key, value) VALUES ('delivery_fee', '80')`;
  await sql`
    INSERT INTO feed_types (name) VALUES
      ('STARTER LUNTIAN 50KLS'),
      ('STARGROW LUNTIAN 50KLS'),
      ('GROWER LUNTIAN 50KLS'),
      ('FINISHER LUNTIAN 50KLS'),
      ('PRE-STARTER LUNTIAN 50KLS')
  `;
  await sql`
    INSERT INTO feed_prices (feed_type_id, price_per_bag, delivery_fee_per_bag, effective_date)
    SELECT id, 1625, 70, '2026-01-01'::date FROM feed_types WHERE name = 'STARTER LUNTIAN 50KLS'  UNION ALL
    SELECT id, 1595, 70, '2026-01-01'::date FROM feed_types WHERE name = 'STARGROW LUNTIAN 50KLS' UNION ALL
    SELECT id, 1575, 70, '2026-01-01'::date FROM feed_types WHERE name = 'GROWER LUNTIAN 50KLS'   UNION ALL
    SELECT id, 1635, 80, '2026-03-11'::date FROM feed_types WHERE name = 'STARTER LUNTIAN 50KLS'  UNION ALL
    SELECT id, 1605, 80, '2026-03-11'::date FROM feed_types WHERE name = 'STARGROW LUNTIAN 50KLS' UNION ALL
    SELECT id, 1585, 80, '2026-03-11'::date FROM feed_types WHERE name = 'GROWER LUNTIAN 50KLS'   UNION ALL
    SELECT id, 1735, 80, '2026-03-23'::date FROM feed_types WHERE name = 'STARTER LUNTIAN 50KLS'  UNION ALL
    SELECT id, 1705, 80, '2026-03-23'::date FROM feed_types WHERE name = 'STARGROW LUNTIAN 50KLS' UNION ALL
    SELECT id, 1685, 80, '2026-03-23'::date FROM feed_types WHERE name = 'GROWER LUNTIAN 50KLS'   UNION ALL
    SELECT id, 1785, 80, '2026-04-24'::date FROM feed_types WHERE name = 'STARTER LUNTIAN 50KLS'  UNION ALL
    SELECT id, 1755, 80, '2026-04-24'::date FROM feed_types WHERE name = 'STARGROW LUNTIAN 50KLS' UNION ALL
    SELECT id, 1735, 80, '2026-04-24'::date FROM feed_types WHERE name = 'GROWER LUNTIAN 50KLS'
  `;
}

// One-time: give every existing batch a C# of caretaker initials + a number
// in the order the batches were created (JM-001, JM-002, ...).
// Runs while the (user_id, batch_number) unique constraint is dropped.
async function renumberBatchCodesOnce() {
  const name = 'renumber_batch_codes_v1';
  await sql`CREATE TABLE IF NOT EXISTS app_migrations (name TEXT PRIMARY KEY, ran_at TIMESTAMPTZ DEFAULT NOW())`;
  const [done] = await sql`SELECT name FROM app_migrations WHERE name = ${name}`;
  if (done) return;

  const rows = await sql`
    SELECT b.id, b.user_id, c.name AS client_name
    FROM batches b LEFT JOIN clients c ON c.id = b.client_id
    ORDER BY b.user_id, b.created_at ASC NULLS LAST, b.id ASC
  `;
  const counters = new Map<string, number>();
  const ids: number[] = [];
  const codes: string[] = [];
  for (const r of rows) {
    const prefix = codePrefix(r.client_name as string | null);
    const key = `${r.user_id}:${prefix}`;
    const n = (counters.get(key) ?? 0) + 1;
    counters.set(key, n);
    ids.push(r.id as number);
    codes.push(formatCode(prefix, n));
  }

  if (ids.length > 0) {
    await rawQuery(
      `UPDATE batches b SET batch_number = v.code
       FROM unnest($1::int[], $2::text[]) AS v(id, code)
       WHERE b.id = v.id`,
      [ids, codes],
    );
  }
  await sql`INSERT INTO app_migrations (name) VALUES (${name}) ON CONFLICT DO NOTHING`;
}
