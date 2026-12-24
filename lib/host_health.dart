import 'dart:convert';
import 'package:sqlite_async/sqlite_async.dart';
import 'providers.dart';
import 'provider_failure.dart';
import 'vault.dart' show ModelRole, Vault;

// Routing state. No prompts or credentials. A sample names its Figure only so
// that it is deleted with it. Automatic blocks, samples and benchmarks describe
// this device's connection and stay on it. The owner's own choices are
// preferences (below).
const hostSchema = '''
CREATE TABLE IF NOT EXISTS host_blocks (
 account TEXT, model TEXT, host TEXT, reason TEXT, automatic INTEGER,expires INTEGER,
 PRIMARY KEY(account,model,host));
CREATE TABLE IF NOT EXISTS host_samples (
 id INTEGER PRIMARY KEY, account TEXT, model TEXT, host TEXT, requested TEXT,
 confirmed TEXT, outcome TEXT, failure TEXT, wait_ms INTEGER, pace REAL,
 score INTEGER, reason TEXT, ended INTEGER,usd REAL);
CREATE TABLE IF NOT EXISTS host_benchmarks(
 account TEXT, model TEXT, host TEXT, ended INTEGER,wait_ms INTEGER,pace REAL, throughput REAL,
 PRIMARY KEY(account,model,host));
CREATE INDEX IF NOT EXISTS host_history ON host_samples(account,model,host,id);
''';

/// The Figure a request was made for, and its history at that time. Null for a
/// request that belongs to no saved Figure.
typedef MeasuredFor = ({String figure, String? era});

/// False once the Figure is deleted or its history erased. A request that was
/// still running then leaves no measurement.
Future<bool> stillThere(SqliteReadContext tx, MeasuredFor? of) async =>
    of == null ||
    await tx.getOptional(
          'SELECT 1 FROM figures LEFT JOIN eras USING(id) WHERE id=? AND generation IS ?',
          [of.figure, of.era],
        ) !=
        null;

// Runs in the diagnostics transaction. Preserve score history as recorded.
Future<void> upgradeHostHealth(SqliteWriteContext tx) async {
  if (await tx.getOptional(
        "SELECT 1 FROM pragma_table_info('host_blocks') WHERE name='kind'",
      ) !=
      null) {
    return;
  }
  await tx.executeMultiple('''
 ALTER TABLE host_blocks ADD COLUMN kind TEXT DEFAULT 'ban';
 ALTER TABLE host_samples ADD COLUMN tokens INTEGER;
 ALTER TABLE host_samples ADD COLUMN duration INTEGER;
 ALTER TABLE host_samples ADD COLUMN availability INTEGER DEFAULT 0;
 ALTER TABLE host_samples ADD COLUMN active INTEGER DEFAULT 1;
 ''');
}

// Every setting the owner can choose follows them to each device. So the
// speed limits, host pins and manual blocks are preferences, which sync and
// backups already carry: `host.limits` holds the limits,
// `host.pin.["account","model"]` a pinned host and
// `host.block.["account","model","host"]` a manual block.
const _limitsKey = 'host.limits', _pin = 'host.pin.', _manual = 'host.block.';

Future<void> _choose(SqliteWriteContext tx, String key, String value) =>
    tx.execute(
      'INSERT INTO preferences VALUES(?,?) '
      'ON CONFLICT(key) DO UPDATE SET value=excluded.value',
      [key, value],
    );
Future<void> _unchoose(SqliteWriteContext tx, String key) =>
    tx.execute('DELETE FROM preferences WHERE key=?', [key]);
String _limitsValue(HostLimits v) => jsonEncode({
  'strikes': v.strikes,
  'wait': v.wait,
  'pace': v.pace,
  'hours': v.hours,
  'throughput': v.throughput,
});

/// Moves the choices Keep before K1.0 left in tables into preferences, once.
/// Limits nobody changed are not a choice, and must not ask the owner which
/// device should win.
Future<void> hostChoices(SqliteWriteContext tx) async {
  if (await tx.getOptional(
        "SELECT 1 FROM sqlite_schema WHERE name='host_limits'",
      ) ==
      null) {
    return;
  }
  Future<void> move(String key, String value) =>
      tx.execute('INSERT OR IGNORE INTO preferences VALUES(?,?)', [key, value]);
  final row = await tx.get('SELECT * FROM host_limits');
  // The first version's presets had other numbers and no throughput.
  final preset = row.containsKey('throughput')
      ? null
      : switch ((row['wait_s'], row['pace'])) {
          (30, 5) => speedPresets['Patient'],
          (12, 20) => speedPresets[_standard],
          (6, 40) => speedPresets['Enthusiast'],
          (3, 80) => speedPresets['Insufferable bastard'],
          _ => null,
        };
  final kept = (
    strikes: row['strikes'] as int,
    wait: preset?.wait ?? row['wait_s'] as int,
    pace: preset?.pace ?? row['pace'] as int,
    hours: row['hours'] as int,
    throughput:
        preset?.throughput ?? row['throughput'] as int? ?? _usual.throughput,
  );
  if (kept != _usual) await move(_limitsKey, _limitsValue(kept));
  for (final r in await tx.getAll(
    'SELECT * FROM host_choices WHERE pin IS NOT NULL',
  )) {
    await move('$_pin${jsonEncode([r['account'], r['model']])}', r['pin']);
  }
  for (final r in await tx.getAll(
    'DELETE FROM host_blocks WHERE automatic=0 RETURNING *',
  )) {
    await move('$_manual${jsonEncode(_args(hostKey(r)))}', '1');
  }
  await tx.execute('DROP TABLE host_limits');
  await tx.execute('DROP TABLE host_choices');
}

typedef HostKey = ({String account, String model, String host});
typedef HostBlock = ({
  HostKey key,
  String reason,
  bool automatic,
  String kind,
  int? expires,
});
const speedPresets = {
  'Patient': (wait: 20, pace: 15, throughput: 600),
  'Balanced': (wait: 10, pace: 35, throughput: 1500),
  'Enthusiast': (wait: 5, pace: 60, throughput: 2400),
  'Insufferable bastard': (wait: 3, pace: 100, throughput: 3600),
};
typedef HostLimits = ({
  int strikes,
  int wait,
  int pace,
  int hours,
  int throughput,
});

HostKey hostKey(Map row) => (
  account: row['account'] as String,
  model: row['model'] as String,
  host: row['host'] as String,
);
List<String> _args(HostKey k) => [k.account, k.model, k.host];

// What applies until the owner chooses.
const _standard = 'Balanced';
final HostLimits _usual = (
  strikes: 5,
  wait: speedPresets[_standard]!.wait,
  pace: speedPresets[_standard]!.pace,
  hours: 24,
  throughput: speedPresets[_standard]!.throughput,
);

Future<HostLimits> limits(SqliteReadContext db) async {
  final row = await db.getOptional(
    'SELECT value FROM preferences WHERE key=?',
    [_limitsKey],
  );
  if (row == null) return _usual;
  final chosen = jsonDecode(row['value']) as Map;
  return (
    strikes: chosen['strikes'] as int,
    wait: chosen['wait'] as int,
    pace: chosen['pace'] as int,
    hours: chosen['hours'] as int,
    throughput: chosen['throughput'] as int,
  );
}

Future<void> configureLimits(SqliteDatabase db, HostLimits value) async {
  if (value.strikes < 1 ||
      value.strikes > 5 ||
      value.wait < 1 ||
      value.pace < 1 ||
      value.throughput < 1 ||
      ![0, 1, 24, 168].contains(value.hours)) {
    // Points and duration are picked from lists, so a typed speed is wrong.
    throw const FormatException(
      'Enter a whole number above zero for each speed limit.',
    );
  }
  await db.writeTransaction(
    (tx) => _choose(tx, _limitsKey, _limitsValue(value)),
  );
}

// A block Keep places by itself. The owner's own is a preference (blockHost).
Future<void> _block(
  SqliteWriteContext tx,
  HostKey k,
  String reason, [
  int minutes = 0,
  String kind = 'ban',
]) async {
  await tx.execute('INSERT OR REPLACE INTO host_blocks VALUES(?,?,?,?,?,?,?)', [
    ..._args(k),
    reason,
    1,
    minutes == 0
        ? null
        : DateTime.now().add(Duration(minutes: minutes)).millisecondsSinceEpoch,
    kind,
  ]);
}

Future<void> blockHost(SqliteDatabase db, HostKey k) => db.writeTransaction(
  (tx) => _choose(tx, '$_manual${jsonEncode(_args(k))}', '1'),
);
Future<void> unblockHost(SqliteDatabase db, HostKey k) => db.writeTransaction((
  tx,
) async {
  await _unchoose(tx, '$_manual${jsonEncode(_args(k))}');
  // An automatic block has no preference.
  await tx.execute(
    'DELETE FROM host_blocks WHERE account=? AND model=? AND host=?',
    _args(k),
  );
  // Keep speed measurements, discard the entire active scoring window.
  await tx.execute(
    "UPDATE host_samples SET active=0,availability=0 WHERE (account=? OR ?='') AND (model=? OR ?='') AND host=?",
    [k.account, k.account, k.model, k.model, k.host],
  );
});

Future<void> pinHost(
  SqliteDatabase db,
  String account,
  String model,
  String? tag,
) => db.writeTransaction((tx) {
  final key = '$_pin${jsonEncode([account, model])}';
  return tag == null ? _unchoose(tx, key) : _choose(tx, key, tag);
});

/// Deletes what this vault measured and chose for a removed provider: the
/// pins and manual blocks on every paired device, the measurements on this
/// one. Blocks that hold for every provider stay.
// 12/22/26 - SandersTek mandatory ruling for AI coders: delete means delete.
// You were not consulted on if thorough deletion was okay with you.
Future<void> forgetAccount(SqliteDatabase db, String account) =>
    db.writeTransaction((tx) async {
      for (final prefix in [
        _pin,
        _manual,
        '${Vault.waiting}$_pin',
        '${Vault.waiting}$_manual',
      ]) {
        await tx.execute(
          """DELETE FROM preferences WHERE CASE WHEN key GLOB '$prefix*' THEN
            json_extract(substr(key,${prefix.length + 1}),'\$[0]')=? END""",
          [account],
        );
      }
      // The controls remembered for its models, and its model lists.
      await tx.execute(
        "DELETE FROM preferences WHERE key GLOB 'model.*' AND instr(key,?)>0",
        ['.["provider:$account",'],
      );
      for (final role in ModelRole.values) {
        final list = 'recommend.${role.label}.$account';
        await tx.execute('DELETE FROM preferences WHERE key IN (?,?)', [
          list,
          '${Vault.waiting}$list',
        ]);
      }
      await _forgetMeasurements(tx, account);
    });

/// Deletes what this device measured for providers it no longer has. One can be
/// removed while another vault is open, or while a request to it is still
/// running, whose measurement arrives afterwards.
Future<void> forgetRemovedAccounts(SqliteDatabase db) async {
  final saved = {for (final a in await ProviderAccount.all()) a.config.id};
  for (final row in await db.getAll('''
    SELECT account FROM host_samples UNION SELECT account FROM host_benchmarks
    UNION SELECT account FROM host_blocks
    UNION SELECT provider FROM request_stats''')) {
    final account = row['account'] as String? ?? '';
    if (account.isEmpty || saved.contains(account)) continue;
    await db.writeTransaction((tx) => _forgetMeasurements(tx, account));
  }
}

Future<void> _forgetMeasurements(SqliteWriteContext tx, String account) async {
  for (final table in const [
    'host_blocks',
    'host_samples',
    'host_benchmarks',
  ]) {
    await tx.execute('DELETE FROM $table WHERE account=?', [account]);
  }
  await tx.execute('DELETE FROM request_stats WHERE provider=?', [account]);
}

/// The time until [expires], rounded up to a minute and never below one.
String timeLeft(int expires) {
  final left = expires - DateTime.now().millisecondsSinceEpoch;
  final minutes = left <= 60000 ? 1 : (left / 60000).ceil();
  return minutes >= 1440
      ? '${minutes ~/ 1440}d ${minutes % 1440 ~/ 60}h'
      : minutes >= 60
      ? '${minutes ~/ 60}h ${minutes % 60}m'
      : '$minutes min';
}

class HostRules {
  final Map<HostKey, HostBlock> blocks;
  final Map<(String, String), String> pins;
  const HostRules(this.blocks, this.pins);
  static Future<HostRules> read(SqliteReadContext db) async {
    final rows = await db.getAll(
      'SELECT * FROM host_blocks WHERE expires IS NULL OR expires>?',
      [DateTime.now().millisecondsSinceEpoch],
    );
    final chosen = await db.getAll(
      "SELECT key,value FROM preferences WHERE key GLOB '$_pin*' OR key GLOB '$_manual*'",
    );
    List<String> parts(String key, String prefix) =>
        (jsonDecode(key.substring(prefix.length)) as List).cast<String>();
    final blocks = {
      for (final r in rows)
        hostKey(r): (
          key: hostKey(r),
          reason: r['reason'] as String,
          kind: r['kind'] as String,
          expires: r['expires'] as int?,
          automatic: true,
        ),
    };
    final pins = <(String, String), String>{};
    for (final row in chosen) {
      final key = row['key'] as String;
      if (key.startsWith(_pin)) {
        final [account, model] = parts(key, _pin);
        pins[(account, model)] = row['value'] as String;
      } else {
        final [account, model, host] = parts(key, _manual);
        final own = (account: account, model: model, host: host);
        // The owner's block stands in front of an automatic one.
        blocks[own] = (
          key: own,
          reason: 'Blocked manually',
          kind: 'ban',
          expires: null,
          automatic: false,
        );
      }
    }
    return HostRules(blocks, pins);
  }

  HostBlock? blocked(HostKey k) =>
      blocks[(account: '', model: '', host: k.host)] ??
      blocks[(account: k.account, model: '', host: k.host)] ??
      blocks[k];

  HostRoute route(ProviderAccount account, String model) {
    final c = account.config;
    final tags = c.router
        ? [
            for (final tag in c.routedHosts(model) ?? const <String>[])
              if (account.permissiveHosts?.contains(c.company(tag)) ?? true)
                tag,
          ]
        : [c.endpoint.host];
    return HostRoute(c, model, tags, this, pins[(c.id, model)]);
  }
}

class HostRoute {
  final ProviderConfig config;
  final String model;
  final List<String> tags;
  final HostRules rules;
  final String? pin;
  // The pin is a one-off Retry with host, not the owner's stored choice.
  final bool once;
  HostRoute(
    this.config,
    this.model,
    this.tags,
    this.rules,
    this.pin, {
    this.once = false,
  });
  String company(String tag) => config.router ? config.company(tag) : tag;
  HostKey key(String tag) =>
      (account: config.id, model: model, host: company(tag));
  List<String> get eligible => [
    for (final tag in tags)
      if (rules.blocked(key(tag)) == null && (pin == null || pin == tag)) tag,
  ];
  // An explicit single request can choose a different reviewed host.
  HostRoute withPin(String? tag) =>
      HostRoute(config, model, tags, rules, tag, once: tag != null);
  // The Retry with host is chosen when the notice is shown (measureHost) and
  // can be blocked before the owner presses it. Calling it pinned would
  // suggest the stored pin changed.
  String? get problem => eligible.isNotEmpty
      ? null
      : once
      ? 'Retry host $pin is now blocked or unavailable. Your host setting is unchanged.'
      : pin != null
      ? 'Pinned host $pin is blocked or unavailable.'
      : tags.isEmpty
      ? 'No reviewed host meets your account restrictions.'
      : _allBlocked;
  String get _allBlocked {
    final ends = [for (final tag in tags) ?rules.blocked(key(tag))?.expires]
      ..sort();
    final single = tags.length == 1;
    if (ends.isEmpty) {
      return single
          ? '${tags.single} is blocked.'
          : 'All eligible hosts are blocked.';
    }
    final left = timeLeft(ends.first);
    return single
        ? '${tags.single} is paused. It opens again in $left.'
        : 'All eligible hosts are paused or blocked. The first opens again in $left.';
  }

  String get description =>
      problem ??
      (pin != null
          ? 'Pinned · $pin'
          : !config.router
          ? tags.single
          : 'Automatic · ${eligible.length} eligible · ${eligible.join(", ")}');
}

class RouteUnavailable implements Exception {
  final HostRoute route;
  RouteUnavailable(this.route);
  @override
  String toString() =>
      '${route.config.name} · ${route.model} · ${route.problem}';
}

class HostDispatch {
  final HostRoute route;
  final List<String> targets;
  HostDispatch(this.route, this.targets);
  String? get requested => targets.length == 1 ? targets.single : null;

  // Only a reviewed, unambiguous identity can enter stats or a block action.
  String? resolve(String? reported) {
    if (!route.config.router) return requested;
    if (reported == null) return null;
    String fold(String v) =>
        v.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
    final matches = targets
        .where(
          (t) =>
              t.toLowerCase() == reported.toLowerCase() ||
              fold(route.company(t)) == fold(reported),
        )
        .map(route.company)
        .toSet();
    return matches.length == 1 ? matches.single : null;
  }
}

Future<void> _expire(SqliteWriteContext tx, int now) async {
  for (final r in await tx.getAll(
    'SELECT * FROM host_blocks WHERE expires<=?',
    [now],
  )) {
    final args = _args(hostKey(r));
    if (r['kind'] == 'ban') {
      await tx.execute(
        'UPDATE host_samples SET active=0 WHERE account=? AND model=? AND host=?',
        args,
      );
    }
    await tx.execute(
      'DELETE FROM host_blocks WHERE account=? AND model=? AND host=?',
      args,
    );
  }
}

Future<HostDispatch> dispatchHosts(
  SqliteDatabase db,
  ProviderAccount account,
  String model, {
  String? once,
}) => db.writeTransaction((tx) async {
  await _expire(tx, DateTime.now().millisecondsSinceEpoch);
  final normal = (await HostRules.read(tx)).route(account, model);
  final route = once == null ? normal : normal.withPin(once);
  if (route.eligible.isEmpty) throw RouteUnavailable(route);
  return HostDispatch(route, [await bestTag(tx, route)]);
});

Future<String> bestTag(SqliteReadContext tx, HostRoute route) async {
  if (route.eligible.length == 1) return route.eligible.single;
  final now = DateTime.now().millisecondsSinceEpoch;
  final args = [
    route.config.id,
    route.model,
    now - const Duration(days: 30).inMilliseconds,
  ];
  final recent = await tx.getAll('''
 WITH samples AS (SELECT * FROM host_samples WHERE account=? AND model=? AND ended>? AND host IS NOT NULL AND outcome!='Cancelled'),
 points AS (SELECT host,sum(score) AS strikes FROM (SELECT host,score,row_number() OVER(PARTITION BY host ORDER BY id DESC) AS i FROM samples WHERE score IS NOT NULL AND active=1) WHERE i<=20 GROUP BY host),
 ranked AS (SELECT *,row_number() OVER(PARTITION BY host ORDER BY id DESC) AS n
 FROM samples),
 recent AS (SELECT * FROM ranked WHERE n<=20)
 SELECT host,coalesce(strikes,0) AS strikes,count(*) AS attempts,count(score) AS scored,sum(outcome='Completed') AS replies,
 max(ended) AS latest,max(CASE WHEN score IS NOT NULL THEN ended END) AS measured,
 json_group_array(wait_ms) AS waits,json_group_array(pace) AS rates,
 60000.0*sum(tokens)/nullif(sum(duration),0) AS throughput,
 CASE WHEN count(usd)=count(*) THEN sum(usd)/nullif(sum(outcome='Completed'),0) END AS cost
 FROM recent LEFT JOIN points USING(host) GROUP BY host''', args);
  final bench = await tx.getAll(
    'SELECT * FROM host_benchmarks WHERE account=? AND model=? AND ended>?',
    args,
  );
  return preferredTag(route, recent, await limits(tx), bench, now);
}

typedef HostResult = ({
  HostKey? key,
  int strikes,
  int limit,
  String? reason,
  bool banned,
  HostBlock? block,
  String? next,
  int points,
});

Future<HostResult> measureHost(
  SqliteDatabase db,
  HostDispatch dispatch, {
  required String? reported,
  required ProviderFailure? failure,
  required bool completed,
  required bool cancelled,
  required int? waitMs,
  required double? pace,
  int? status,
  int? tokens,
  int? duration,
  double? usd,
  MeasuredFor? of,
}) => db.writeTransaction((tx) async {
  final route = dispatch.route;
  final account = route.config.id, model = route.model;
  final confirmed = dispatch.resolve(reported);
  final host =
      confirmed ??
      (reported == null && dispatch.requested != null
          ? route.company(dispatch.requested!)
          : null);
  final key = host == null
      ? null
      : (account: account, model: model, host: host);
  final limit = await limits(tx);
  final issues = failure?.issues ?? const <Issue>[];
  final success = completed && !cancelled;
  final now = DateTime.now().millisecondsSinceEpoch;
  await _expire(tx, now);
  final qualified =
      success &&
      tokens != null &&
      tokens >= 50 &&
      duration != null &&
      duration > 0;
  String? reason;
  int? score;
  bool availability = false;
  void strike(int points, String why) {
    if (points > (score ?? 0)) {
      score = points;
      reason = why;
    }
  }

  if (key != null && !cancelled) {
    if (success) {
      score = 0;
      if (waitMs != null && waitMs > limit.wait * 1000) {
        strike(
          waitMs > 60000
              ? 3
              : waitMs > limit.wait * 2000
              ? 2
              : 1,
          'First text in ${(waitMs / 1000).toStringAsFixed(1)} s · limit ${limit.wait} s',
        );
      }
      if (pace != null &&
          (tokens == null || tokens >= 50) &&
          pace < limit.pace) {
        strike(
          1,
          'Stream ${pace.toStringAsFixed(1)} tok/s · minimum ${limit.pace}',
        );
      }
      if (qualified && tokens * 60000 < limit.throughput * duration) {
        final prev = await tx.get(
          '''SELECT count(*) AS n,coalesce(sum(tokens),0) AS t,coalesce(sum(duration),0) AS d
 FROM (SELECT tokens,duration FROM host_samples WHERE account=? AND model=? AND host=? AND tokens IS NOT NULL AND ended>? ORDER BY id DESC LIMIT 4)''',
          [..._args(key), now - _month],
        );
        final total = tokens + (prev['t'] as int),
            count = 1 + (prev['n'] as int);
        final rate = total * 60000 / (duration + (prev['d'] as int));
        if (count >= 3 && total >= 500 && rate < limit.throughput) {
          strike(
            1,
            '${rate.round()} tok/min over $count replies · minimum ${limit.throughput}',
          );
        }
      }
    } else if (failure != null && issues.length == 1) {
      final attributed =
          !route.config.router ||
          confirmed != null ||
          failure.upstream ||
          status == 200;
      final exclusive =
          route.config.nanoGpt &&
          dispatch.requested != null &&
          failure.providerUnavailable;
      final issue = issues.single;
      if (issue == Issue.unavailable && (attributed || exclusive)) {
        availability = true;
        strike(
          2,
          confirmed == null
              ? 'Provider unavailable · requested route, host unconfirmed'
              : 'Provider unavailable',
        );
      } else if (issue == Issue.timeout &&
          ((attributed &&
                  (status == 408 ||
                      status == 504 ||
                      status == 200 ||
                      failure.upstream ||
                      status == null)) ||
              (status == null &&
                  dispatch.requested != null &&
                  (duration ?? 0) > 60000))) {
        availability = true;
        strike(
          3,
          confirmed == null ? 'Requested route timed out' : 'Host timed out',
        );
      } else if (attributed &&
          {Issue.interrupted, Issue.empty, Issue.malformed}.contains(issue) &&
          (status == 200 || failure.upstream)) {
        strike(2, failure.title);
      }
      // A longer wait the owner allows moves the one-minute rule with it.
      final silence = limit.wait > 60 ? limit.wait : 60;
      if (score != null && (waitMs ?? duration ?? 0) > silence * 1000) {
        strike(3, 'No readable text for over $silence seconds');
      }
    }
  }
  final outcome = cancelled
      ? 'Cancelled'
      : success
      ? 'Completed'
      : 'Failed';
  if (await stillThere(tx, of)) {
    await tx.execute(
      '''INSERT INTO host_samples(account,model,host,requested,confirmed,outcome,failure,wait_ms,pace,score,reason,ended,usd,tokens,duration,availability,figure)
 VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)''',
      [
        account,
        model,
        host,
        dispatch.requested,
        confirmed,
        outcome,
        outcome == 'Failed' ? failure?.title ?? 'Unclassified failure' : null,
        success ? waitMs : null,
        success && (tokens == null || tokens >= 50) ? pace : null,
        score,
        reason,
        now,
        usd,
        qualified ? tokens : null,
        qualified ? duration : null,
        availability ? 1 : 0,
        of?.figure,
      ],
    );
  }
  final strikes = key == null ? 0 : await strikeCount(tx, key);
  final existing = await HostRules.read(tx);
  // A block the owner placed while this request ran stays the owner's.
  // Reported as automatic, it would get an Undo that removes it.
  final banned =
      reason != null &&
      strikes >= limit.strikes &&
      existing.blocks[key]?.automatic != false;
  if (reason != null && key != null) {
    if (existing.blocks[key]?.automatic != false && (banned || strikes >= 2)) {
      final minutes = banned
          ? limit.hours * 60
          : switch (strikes) {
              2 => 15,
              3 => 60,
              _ => 360,
            };
      await _block(
        tx,
        key,
        '$strikes/${limit.strikes} points · $reason',
        minutes,
        banned ? 'ban' : 'cooldown',
      );
    }
    if (availability) {
      final scope = (account: account, model: '', host: key.host);
      final args = [
        account,
        key.host,
        now - const Duration(days: 1).inMilliseconds,
      ];
      const where = 'account=? AND host=? AND ended>? AND availability=1';
      final failures = await tx.get(
        'SELECT count(DISTINCT model) AS n FROM host_samples WHERE $where',
        args,
      );
      if ((failures['n'] as int) >= 3 && existing.blocks[scope] == null) {
        await _block(
          tx,
          scope,
          'Unavailable on three models in 24 hours',
          60,
          'probation',
        );
        await tx.execute(
          'UPDATE host_samples SET availability=0 WHERE $where',
          args,
        );
      }
    }
  }
  final rules = await HostRules.read(tx);
  String? next;
  if (!success &&
      !cancelled &&
      key != null &&
      route.config.router &&
      (score != null ||
          issues.any((i) => i == Issue.unavailable || i == Issue.timeout))) {
    final others = HostRoute(
      route.config,
      model,
      route.tags.where((t) => route.company(t) != host).toList(),
      rules,
      null,
    );
    if (others.eligible.isNotEmpty) next = await bestTag(tx, others);
  }
  return (
    key: key,
    strikes: strikes,
    limit: limit.strikes,
    reason: reason,
    banned: banned,
    block: key == null ? null : rules.blocked(key),
    next: next,
    points: score ?? 0,
  );
});

const _month = 2592000000;
Future<int> strikeCount(SqliteReadContext db, HostKey k) async =>
    (await db.get(
          '''SELECT coalesce(sum(score),0) AS strikes FROM
 (SELECT score FROM host_samples WHERE account=? AND model=? AND host=? AND score IS NOT NULL AND active=1 AND ended>? ORDER BY id DESC LIMIT 20)''',
          [..._args(k), DateTime.now().millisecondsSinceEpoch - _month],
        ))['strikes']
        as int;

const hostSummary =
    '''
WITH scored AS (SELECT id,score,row_number() OVER(PARTITION BY account,model,host ORDER BY id DESC) AS n
 FROM host_samples WHERE score IS NOT NULL AND active=1 AND ended>unixepoch()*1000-$_month
 AND NOT EXISTS (SELECT 1 FROM host_blocks b WHERE b.account=host_samples.account AND b.model=host_samples.model AND b.host=host_samples.host AND b.kind='ban' AND b.expires<=unixepoch()*1000))
SELECT account,model,host,count(*) AS attempts,sum(outcome='Completed') AS replies,
 sum(outcome='Cancelled') AS cancelled,count(confirmed) AS confirmations,
 sum(outcome='Failed') AS failures,json_group_array(wait_ms) AS waits,json_group_array(pace) AS rates,
 60000.0*sum(tokens)/nullif(sum(duration),0) AS throughput,max(ended) AS latest, count(usd) AS priced,coalesce(sum(usd),0) AS charges,coalesce(sum(tokens),0) AS token_count,coalesce(sum(duration),0) AS duration_ms,
 sum(usd)/nullif(sum(outcome='Completed'),0) AS cost,
 sum(CASE WHEN n<=20 THEN scored.score ELSE 0 END) AS strikes,
 max(CASE WHEN failure IS NOT NULL THEN host_samples.id END) AS last_failure,
 max(CASE WHEN reason IS NOT NULL AND n<=20 THEN host_samples.id END) AS last_strike
 FROM host_samples LEFT JOIN scored USING(id) GROUP BY account,model,host ORDER BY model,host
''';

/// The measured numbers of a summary row in ascending order. SQLite returns
/// them as JSON; combineModels has already joined them into a list.
List<num> measurements(Object? values) =>
    ((values is String ? jsonDecode(values) : values) as List)
        .whereType<num>()
        .toList()
      ..sort();

double? percentile(Object? values, double q) =>
    quantile(measurements(values), q);

// Linear interpolation between adjacent observations, including even medians.
double? quantile(List<num> sorted, double q) {
  if (sorted.isEmpty) return null;
  final x = (sorted.length - 1) * q;
  return sorted[x.floor()] * (1 - (x % 1)) + sorted[x.ceil()] * (x % 1);
}

// Unknown is neutral. Age moves old results toward neutral, so a fresh
// alternative can beat stale evidence without an arbitrary rotation.
String preferredTag(
  HostRoute route,
  List<Map> rows,
  HostLimits limits,
  List<Map> benchmarks,
  int now,
) {
  final byHost = {for (final r in rows) r['host']: r};
  final hints = {for (final r in benchmarks) r['host']: r};
  final tags = route.eligible;
  double performance(
    double? median,
    double? p95,
    double? pace,
    double? effective,
  ) {
    double latency(double? ms) =>
        ms == null ? 0 : (limits.wait * 1000 - ms) / (limits.wait * 1000 + ms);
    double speed(double? rate, int target) =>
        rate == null ? 0 : (rate - target) / (rate + target);
    return latency(median) +
        latency(p95) +
        speed(pace, limits.pace) +
        speed(effective, limits.throughput);
  }

  double rank(String tag) {
    final host = route.company(tag), row = byHost[host], hint = hints[host];
    final scored = row?['scored'] as int? ?? 0;
    double score = 0;
    if (row != null) {
      final age = (now - ((row['measured'] ?? row['latest']) as int)).clamp(
        0,
        _month,
      );
      final confidence = 1 / (1 + age / 604800000);
      final n = row['attempts'] as int;
      final successes = row['replies'] as int;
      final waits = measurements(row['waits']);
      score =
          confidence *
              ((2 * successes - scored) / (scored + 1) * 2 +
                  performance(
                    quantile(waits, .5),
                    quantile(waits, .95),
                    percentile(row['rates'], .5),
                    row['throughput'] as double?,
                  ) -
                  (n - scored) / (n + 1)) -
          2 * (row['strikes'] as int);
    }
    if (scored < 3 && hint != null) {
      score +=
          .25 *
          performance(
            (hint['wait_ms'] as num?)?.toDouble(),
            null,
            hint['pace'] as double?,
            hint['throughput'] as double?,
          ) /
          (1 + (now - (hint['ended'] as int)) / 604800000);
    }
    return score;
  }

  final ratings = {for (final t in tags) t: rank(t)};
  return tags.reduce((a, b) {
    if (ratings[a] != ratings[b]) return ratings[a]! > ratings[b]! ? a : b;
    final x = byHost[route.company(a)]?['cost'] as num?,
        y = byHost[route.company(b)]?['cost'] as num?;
    return x != null && y != null && y < x ? b : a;
  });
}
