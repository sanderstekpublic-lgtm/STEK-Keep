import 'dart:convert';
import 'host_health.dart';
import 'package:sqlite_async/sqlite_async.dart';

Future<void> openRequestStats(SqliteDatabase db) => db.writeTransaction((
  tx,
) async {
  // Rows from before K1.0 do not say which Figure they were made for, so they
  // could not be deleted with it. This table belongs only to local
  // diagnostics. Reset it once per vault.
  if (await tx.getOptional(
        "SELECT 1 FROM pragma_table_info('request_stats') WHERE name='figure'",
      ) ==
      null) {
    await tx.execute('DROP TABLE IF EXISTS request_stats');
  }
  await tx.executeMultiple('''
        $hostSchema
        CREATE TABLE IF NOT EXISTS request_stats(
          id INTEGER PRIMARY KEY, provider TEXT NOT NULL, outcome TEXT NOT NULL,
          readable_tokens INTEGER, elapsed_us INTEGER NOT NULL, estimated INTEGER NOT NULL,
          detail TEXT, figure TEXT
        );
        CREATE INDEX IF NOT EXISTS stats_provider ON request_stats(provider);
        CREATE INDEX IF NOT EXISTS stats_receipts ON request_stats(provider) WHERE detail IS NOT NULL;
      ''');
  await upgradeHostHealth(tx);
  await _deleteWithFigure(tx);
  await hostChoices(tx);
});

// 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
// You were not consulted on if thorough deletion was okay with you.
// A measurement goes with its Figure, and with its history when that is erased.
Future<void> _deleteWithFigure(SqliteWriteContext tx) async {
  if (await tx.getOptional(
        "SELECT 1 FROM pragma_table_info('host_samples') WHERE name='figure'",
      ) ==
      null) {
    await tx.execute('ALTER TABLE host_samples ADD COLUMN figure TEXT');
  }
  await tx.executeMultiple('''
    CREATE TRIGGER IF NOT EXISTS stats_figure_gone AFTER DELETE ON figures BEGIN
      DELETE FROM request_stats WHERE figure=OLD.id;
      DELETE FROM host_samples WHERE figure=OLD.id; END;
  ''');
  // No score or summary reads further back than thirty days.
  await tx.execute(
    'DELETE FROM host_samples WHERE ended<=unixepoch()*1000-2592000000',
  );
}

// Only the newest detail per provider is retained. Replace it in the same
// transaction as the sample so a failed insert cannot erase the previous receipt
// or make that provider's tab disappear.
Future<void> saveRequestStats(
  SqliteDatabase db,
  String provider,
  String outcome,
  int? readableTokens,
  int elapsedUs,
  bool estimated,
  Map<String, Object?> fields, {
  MeasuredFor? of,
}) => db.writeTransaction((tx) async {
  if (!await stillThere(tx, of)) return;
  await tx.execute(
    'UPDATE request_stats SET detail=NULL WHERE provider=? AND detail IS NOT NULL',
    [provider],
  );
  await tx.execute(
    'INSERT INTO request_stats(provider,outcome,readable_tokens,elapsed_us,estimated,detail,figure) VALUES(?,?,?,?,?,?,?)',
    [
      provider,
      outcome,
      readableTokens,
      elapsedUs,
      estimated ? 1 : 0,
      jsonEncode(fields),
      of?.figure,
    ],
  );
});

// Keep tabs in first-use order when new measurements arrive.
const requestStatsProviders = r'''
SELECT s.provider, json_extract(s.detail,'$."Last finished request"."Provider"') AS name
FROM request_stats AS s WHERE s.detail IS NOT NULL
ORDER BY (SELECT min(id) FROM request_stats WHERE provider=s.provider)
''';

// Sum tokens and elapsed time before dividing. A 30-second stall in one
// reply must count just as much as 30 seconds spread over several replies.
const requestStatsQuery = '''
WITH totals AS (
  SELECT count(*) AS requests, count(readable_tokens) AS replies, total(estimated) AS estimates,
    total(readable_tokens) AS tokens, sum(elapsed_us) FILTER (WHERE readable_tokens IS NOT NULL) AS elapsed,
    count(*) FILTER (WHERE outcome='Failed') AS failed,
    count(*) FILTER (WHERE outcome='Cancelled') AS cancelled
  FROM request_stats WHERE provider=?1
), block AS (
  SELECT id,readable_tokens,elapsed_us,estimated FROM request_stats
  WHERE provider=?1 AND readable_tokens IS NOT NULL ORDER BY id DESC
  LIMIT (SELECT CASE WHEN replies=0 THEN 0 ELSE 1+(replies-1)%30 END FROM totals)
)
SELECT totals.*, tokens*60000000.0/elapsed AS lifetimeRate,
  (SELECT total(readable_tokens)*60000000.0/sum(elapsed_us) FROM block) AS blockRate,
  (SELECT sum(elapsed_us) FROM block) AS blockElapsed,
  (SELECT json_group_array(readable_tokens*60000000.0/elapsed_us ORDER BY id) FROM block) AS rates,
  (SELECT count(*) FROM block WHERE estimated=1) AS blockEstimates,
  (SELECT detail FROM request_stats WHERE provider=?1 AND detail IS NOT NULL) AS detail
FROM totals
''';
