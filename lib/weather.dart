import 'blackflag.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'appearance.dart';
import 'vault.dart';

typedef WeatherPlace = ({String name, double latitude, double longitude});

typedef Forecast = ({DateTime observed, String line});
typedef WeatherReading = ({
  Forecast forecast,
  double latitude,
  double longitude,
  String unit,
});

// Weather is optional context, not a requirement for answering. Cache by the
// actual forecast request and use the observation's age, not the download time.
// The weather service and the inference provider receive different data;
// the latter gets only conditions. Do not turn the selected place into an
// automatic tracking or background-location feature when changing this adapter.
class Weather {
  static final _cache = <String, Forecast>{};
  static final _requests = <String, Future<Forecast?>>{};
  static Future<Map> _get(Uri uri) async {
    final client = privateClient()
      ..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await privateRequest(client, 'GET', uri);
      final response = await req.close().timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) {
        throw FormatException(
          'The forecast service returned HTTP ${response.statusCode}. Try again later.',
        );
      }
      return await boundedJson(response, 256 * 1024) as Map;
    } on Exception catch (e) {
      // A turn goes out without weather only when this fails with an Exception
      // (conversation.dart), so it must not become a StateError.
      if (e is IOException || e is TimeoutException) {
        throw const FormatException(
          'Could not reach the forecast service. Check the connection and try again.',
        );
      }
      rethrow;
    } finally {
      client.close(force: true);
    }
  }

  static Future<List<WeatherPlace>> search(String town) async {
    final data = await _get(
      Uri.https('geocoding-api.open-meteo.com', '/v1/search', {
        'name': town,
        'count': '8',
      }),
    );
    return [
      for (final r in data['results'] ?? [])
        (
          name: [
            r['name'],
            r['admin1'],
            r['country'],
          ].whereType<String>().join(', '),
          latitude: (r['latitude'] as num).toDouble(),
          longitude: (r['longitude'] as num).toDouble(),
        ),
    ];
  }

  static Future<WeatherPlace> approximate() async {
    final coordinates = await const MethodChannel(
      'keep/weather',
    ).invokeListMethod<double>('locate');
    if (coordinates == null || coordinates.length != 2) {
      throw StateError('No approximate location available.');
    }
    return (
      name: 'Approximate device location',
      latitude: coordinates.first,
      longitude: coordinates.last,
    );
  }

  // The stored place is Figure-specific. Only fresh current conditions belong
  // in inference. Coordinates and town names identify the forecast request and
  // should stay out of the Actor prompt.
  static Future<WeatherReading?> conditions(
    Vault vault,
    String id, {
    bool refresh = false,
  }) async {
    final r = await vault.db.getOptional(
      'SELECT * FROM weather WHERE id=? AND enabled=1',
      [id],
    );
    if (r == null) return null;
    final args = {
      'latitude': (r['latitude'] as num).toStringAsFixed(1),
      'longitude': (r['longitude'] as num).toStringAsFixed(1),
      'current': 'temperature_2m,weather_code',
      'timeformat': 'unixtime',
      'temperature_unit': r['unit'] == 'F' ? 'fahrenheit' : 'celsius',
    };
    final uri = Uri.https('api.open-meteo.com', '/v1/forecast', args);
    final key = uri.toString();
    // Well inside the age [current] still accepts, or a reading reused here
    // could expire while its turn waits and stop the reply.
    _cache.removeWhere(
      (_, value) =>
          !_fresh(value) ||
          DateTime.now().difference(value.observed) >= const Duration(hours: 1),
    );
    final cached = _cache[key];
    final reading = !refresh && cached != null
        ? cached
        : await (_requests[key] ??=
              (() async {
                final data = await _get(uri), current = data['current'];
                if (current is! Map ||
                    current['temperature_2m'] is! num ||
                    current['time'] is! int) {
                  throw const FormatException('Incomplete current conditions.');
                }
                final observed = DateTime.fromMillisecondsSinceEpoch(
                  current['time'] * 1000,
                  isUtc: true,
                );
                final condition = switch (current['weather_code']) {
                  0 => 'clear',
                  1 => 'mostly clear',
                  2 => 'partly cloudy',
                  3 => 'overcast',
                  45 || 48 => 'fog',
                  51 || 53 || 55 => 'drizzle',
                  56 || 57 => 'freezing drizzle',
                  61 || 63 || 65 => 'rain',
                  66 || 67 => 'freezing rain',
                  71 || 73 || 75 || 77 => 'snow',
                  80 || 81 || 82 => 'rain showers',
                  85 || 86 => 'snow showers',
                  95 => 'thunderstorm',
                  96 || 99 => 'thunderstorm with hail',
                  _ => null,
                };
                if (condition == null) return null;
                final line =
                    '${current["temperature_2m"]}°${r["unit"]}, $condition';
                final result = (observed: observed, line: line);
                if (!_fresh(result)) return null;
                return _cache[key] = result;
              })().whenComplete(() {
                // remove returns the in-flight Future. Returning it from this callback
                // made both platforms wait on the very forecast they were completing.
                _requests.remove(key);
              }));
    return reading == null
        ? null
        : (
            forecast: reading,
            latitude: r['latitude'] as double,
            longitude: r['longitude'] as double,
            unit: r['unit'] as String,
          );
  }

  static bool _fresh(Forecast reading) {
    final age = DateTime.now().difference(reading.observed);
    return !age.isNegative && age < const Duration(hours: 3);
  }

  // Permissions can change during a fetch or a long account queue.
  static Future<bool> current(
    Vault vault,
    String id,
    WeatherReading reading,
  ) async =>
      _fresh(reading.forecast) &&
      await vault.db.getOptional(
            'SELECT id FROM weather WHERE id=? AND enabled=1 AND latitude=? AND longitude=? AND unit=?',
            [id, reading.latitude, reading.longitude, reading.unit],
          ) !=
          null;
}

class WeatherPage extends StatefulWidget {
  const WeatherPage(this.vault, this.figure, {super.key});
  final Vault vault;
  final Figure figure;
  @override
  State<WeatherPage> createState() => _WeatherPageState();
}

class _WeatherPageState extends State<WeatherPage>
    with PageOperation<WeatherPage> {
  final town = TextEditingController();
  List<WeatherPlace> matches = [];
  late final rows = widget.vault.db.watch(
    'SELECT * FROM weather WHERE id=?',
    parameters: [widget.figure.id],
  );
  @override
  void dispose() {
    town.dispose();
    super.dispose();
  }

  Future<void> choose(WeatherPlace place) async {
    await widget.vault.db.execute(
      "INSERT INTO weather(id,name,latitude,longitude,unit,enabled) VALUES(?,?,?,?,'C',1) ON CONFLICT(id) DO UPDATE SET name=excluded.name,latitude=excluded.latitude,longitude=excluded.longitude,enabled=1",
      [widget.figure.id, place.name, place.latitude, place.longitude],
    );
    matches = [];
    await refresh();
  }

  Future<void> refresh() async {
    final id = widget.figure.id;
    final reading = await Weather.conditions(widget.vault, id, refresh: true);
    problem =
        reading != null && await Weather.current(widget.vault, id, reading)
        ? reading.forecast.line
        : 'The forecast has no recent reading. Choose Read now again later.';
  }

  @override
  Widget build(BuildContext context) => ReadingPage(
    appBar: PageBar(title: Text('${widget.figure.name} · Weather')),
    body: StreamBuilder(
      stream: rows,
      builder: (_, s) {
        if (s.hasError) return problemText(context, failureText(s.error!));
        final r = s.data?.firstOrNull;
        return ListView(
          padding: pageInset,
          children: [
            TextField(
              controller: town,
              textAlignVertical: LabelledField.text,
              decoration: const InputDecoration(labelText: 'Town or city'),
              onSubmitted: (_) => run('Finding town', search),
            ),
            const SizedBox(height: controlGap),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                actionButton(
                  'Find town',
                  task('Finding town', search),
                  button: OutlinedButton.icon,
                ),
                if (Platform.isAndroid)
                  actionButton(
                    'Use approximate location',
                    task(
                      'Locating',
                      () async => choose(await Weather.approximate()),
                    ),
                  ),
              ],
            ),
            for (final p in matches)
              actionRow(p.name, task('Selecting town', () => choose(p))),
            if (r != null) ...[
              const SizedBox(height: controlGap),
              SwitchListTile(
                title: Text(r['name']),
                subtitle: const Text(
                  'Include fresh temperature and conditions in this Figure’s requests.',
                ),
                value: r['enabled'] == 1,
                onChanged: (v) => run('Updating weather', () async {
                  await widget.vault.db.execute(
                    'UPDATE weather SET enabled=? WHERE id=?',
                    [v ? 1 : 0, widget.figure.id],
                  );
                }),
              ),
              actionRow(
                'Temperature',
                null,
                trailing: inlineChoice<String>(
                  r['unit'],
                  const ['C', 'F'],
                  (u) => '°$u',
                  (u) => run('Updating weather', () async {
                    await widget.vault.db.execute(
                      'UPDATE weather SET unit=? WHERE id=?',
                      [u, widget.figure.id],
                    );
                    if (r['enabled'] == 1) await refresh();
                  }),
                ),
              ),
              actionButton(
                'Read now',
                busy || r['enabled'] != 1
                    ? null
                    : task('Reading weather', refresh),
              ),
            ],
            if (busy) const LinearProgressIndicator(),
            if (problem != null) SelectableText(problem.toString()),
          ],
        );
      },
    ),
  );
  Future<void> search() async {
    matches = await Weather.search(town.text.trim());
    if (matches.isEmpty) problem = 'No matching towns.';
  }
}
