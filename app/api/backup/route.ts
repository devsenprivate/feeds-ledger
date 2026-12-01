import { NextRequest, NextResponse } from 'next/server';
import { requireAuth } from '@/lib/auth';
import { sql, rawQuery } from '@/lib/db';

export async function GET() {
  const { session, error } = await requireAuth();
  if (error) return error;
  const userId = session.userId;

  const [clients, batches, transactions, feedTypes, feedPrices, settings, expenses, pigSales, activityLogs] =
    await Promise.all([
      sql`SELECT * FROM clients WHERE user_id = ${userId} ORDER BY id`,
      sql`SELECT * FROM batches WHERE user_id = ${userId} ORDER BY id`,
      sql`SELECT * FROM transactions WHERE user_id = ${userId} ORDER BY id`,
      sql`SELECT * FROM feed_types WHERE user_id = ${userId} ORDER BY id`,
      sql`SELECT * FROM feed_prices WHERE user_id = ${userId} ORDER BY id`,
      sql`SELECT * FROM settings WHERE user_id = ${userId} ORDER BY key`,
      sql`SELECT * FROM expenses WHERE user_id = ${userId} ORDER BY id`.catch(() => []),
      sql`SELECT * FROM pig_sales WHERE user_id = ${userId} ORDER BY id`.catch(() => []),
      sql`SELECT * FROM activity_logs WHERE user_id = ${userId} ORDER BY id`.catch(() => []),
    ]);

  const backup = {
    version: '1.0',
    app: 'coop-ledger',
    exported_at: new Date().toISOString(),
    tables: {
      clients,
      batches,
      transactions,
      feed_types: feedTypes,
      feed_prices: feedPrices,
      settings,
      expenses,
      pig_sales: pigSales,
      activity_logs: activityLogs,
    },
  };

  const filename = `coop-ledger-backup-${new Date().toISOString().slice(0, 10)}.json`;

  return new NextResponse(JSON.stringify(backup, null, 2), {
    headers: {
      'Content-Type': 'application/json',
      'Content-Disposition': `attachment; filename="${filename}"`,
    },
  });
}

const TABLES_DELETE_ORDER = [
  'activity_logs', 'pig_sales', 'expenses', 'transactions',
  'feed_prices', 'batches', 'clients', 'feed_types', 'settings',
];

const SEQUENCE_TABLES = [
  'clients', 'batches', 'transactions',
  'feed_types', 'feed_prices', 'expenses', 'pig_sales', 'activity_logs',
];

// Restore order (parents before children) and each table's foreign keys,
// so rows whose id had to change can be re-linked to their new parent id.
const RESTORE_ORDER = [
  'settings', 'feed_types', 'clients', 'batches', 'feed_prices',
  'transactions', 'expenses', 'pig_sales', 'activity_logs',
];
const FOREIGN_KEYS: Record<string, Record<string, string>> = {
  batches:      { client_id: 'clients' },
  feed_prices:  { feed_type_id: 'feed_types' },
  transactions: { client_id: 'clients', batch_id: 'batches' },
  expenses:     { batch_id: 'batches' },
  pig_sales:    { batch_id: 'batches' },
};

type Row = Record<string, unknown>;
type IdMaps = Record<string, Map<number, number>>;

async function resetSequence(table: string) {
  await rawQuery(
    `SELECT setval(pg_get_serial_sequence('${table}', 'id'), COALESCE((SELECT MAX(id) FROM "${table}"), 0) + 1, false)`
  );
}

async function insertRows(table: string, cols: string[], rows: Row[]) {
  const colList = cols.map(c => `"${c}"`).join(', ');
  for (let i = 0; i < rows.length; i += 50) {
    const chunk = rows.slice(i, i + 50);
    const placeholders = chunk.map(
      (_, ri) => `(${cols.map((_, ci) => `$${ri * cols.length + ci + 1}`).join(', ')})`
    ).join(', ');
    const values = chunk.flatMap(row => cols.map(c => row[c] ?? null));
    await rawQuery(`INSERT INTO "${table}" (${colList}) VALUES ${placeholders}`, values);
  }
}

// Inserts a table's backup rows for userId. Rows keep their original id
// unless another account already uses it; those get a fresh id, recorded in
// idMaps so child rows (inserted later) point at the right parent.
async function restoreTable(table: string, rows: Row[], userId: number, idMaps: IdMaps) {
  const map = new Map<number, number>();
  idMaps[table] = map;
  if (!rows?.length) return;

  const colRows = (await rawQuery(
    `SELECT column_name FROM information_schema.columns WHERE table_schema = 'public' AND table_name = $1`,
    [table],
  )) as { column_name: string }[];
  const existing = new Set(colRows.map(r => r.column_name));

  const fks = FOREIGN_KEYS[table] ?? {};
  const prepared: Row[] = rows.map(r => {
    const row: Row = { ...r, user_id: userId };
    for (const [col, parent] of Object.entries(fks)) {
      const old = row[col];
      if (old != null) row[col] = idMaps[parent]?.get(Number(old)) ?? old;
    }
    return row;
  });

  const keys = new Set<string>();
  for (const r of prepared) for (const k of Object.keys(r)) keys.add(k);
  const cols = Array.from(keys).filter(k => existing.has(k));

  if (!existing.has('id')) {
    await insertRows(table, cols, prepared);
    return;
  }

  const ids = prepared.map(r => Number(r.id)).filter(Number.isFinite);
  const takenRows = (await rawQuery(
    `SELECT id FROM "${table}" WHERE id = ANY($1::int[])`, [ids],
  )) as { id: number }[];
  const taken = new Set(takenRows.map(r => Number(r.id)));

  const keep = prepared.filter(r => r.id != null && !taken.has(Number(r.id)));
  const moved = prepared.filter(r => r.id == null || taken.has(Number(r.id)));

  await insertRows(table, cols, keep);
  for (const r of keep) map.set(Number(r.id), Number(r.id));
  await resetSequence(table);

  const colsNoId = cols.filter(c => c !== 'id');
  const colList = colsNoId.map(c => `"${c}"`).join(', ');
  const placeholders = colsNoId.map((_, i) => `$${i + 1}`).join(', ');
  for (const r of moved) {
    const [inserted] = (await rawQuery(
      `INSERT INTO "${table}" (${colList}) VALUES (${placeholders}) RETURNING id`,
      colsNoId.map(c => r[c] ?? null),
    )) as { id: number }[];
    if (r.id != null) map.set(Number(r.id), Number(inserted.id));
  }
}

export async function POST(req: NextRequest) {
  const { session, error } = await requireAuth();
  if (error) return error;
  const userId = session.userId;

  let backup: any;
  try {
    backup = await req.json();
  } catch {
    return NextResponse.json({ error: 'Invalid JSON' }, { status: 400 });
  }

  if (backup?.app !== 'coop-ledger' || !backup?.tables) {
    return NextResponse.json({ error: 'Invalid backup file. Make sure you upload a coop-ledger backup.' }, { status: 400 });
  }

  const { tables } = backup;

  // Delete only this user's rows, in reverse FK dependency order —
  // other accounts' data is untouched.
  for (const t of TABLES_DELETE_ORDER) {
    try { await rawQuery(`DELETE FROM "${t}" WHERE user_id = $1`, [userId]); } catch {}
  }

  // Restore in FK dependency order, re-tagged to the restoring user.
  // Keep going past a failed table, but report every failure.
  const idMaps: IdMaps = {};
  const failures: string[] = [];
  for (const t of RESTORE_ORDER) {
    try {
      await restoreTable(t, tables[t] ?? [], userId, idMaps);
    } catch (e) {
      console.error(`restore ${t}:`, e);
      failures.push(`${t}: ${e instanceof Error ? e.message : String(e)}`);
    }
  }

  // Reset sequences so new inserts don't conflict
  for (const t of SEQUENCE_TABLES) {
    try { await resetSequence(t); } catch {}
  }

  if (failures.length) {
    return NextResponse.json(
      { error: `Restore incomplete. Failed tables — ${failures.join('; ')}` },
      { status: 500 },
    );
  }
  return NextResponse.json({ success: true, restored_at: new Date().toISOString() });
}
