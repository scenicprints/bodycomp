import 'dart:io';

import 'package:health/health.dart';

import 'main.dart';
import 'nutrition_sync.dart';

// ═══════════════════════════════════════════════════════════════════════
// WEIGHT SYNC — what you weigh, handed to Health Connect.
//
// The same shared mailbox as the food log (see nutrition_sync.dart), for
// the other half of what BodyComp knows: the logged bodyweight and body
// fat. Workouts reads weight and body-fat records from every app, so once
// they are in Health Connect it has them without talking to this app.
//
// Each DailyLog becomes one weight record and, when it has a body fat
// reading, one body-fat record. Both are instantaneous: a single moment,
// not a span. A log is just a date with no time of day (the log sheet asks
// for the date only and nothing on the save path records when), so the
// moment is local noon of that date. Noon is as far from either midnight
// as a day gets, so no time-zone shift or daylight-saving change can
// carry the record onto the day before or after in another app.
//
// Replaced whole, the way the food total is: delete whatever this app
// wrote of that type on that date (midnight to the last second), then
// write the fresh value. Health Connect only lets an app delete its own
// records, so a reading from a scale app or the watch is never touched.
// A log deleted here is deleted there too.
//
// A small ledger in AppStorage remembers what was last written per date,
// so a log that has not moved is left alone. One stamp covers both
// records: if either value changes, both are rewritten.
//
// Everything here is best effort and silent. No Health Connect, no
// permission, a write that fails: the log is unaffected and the caller
// never hears about it.
//
// The pure half (which dates need writing, what goes in each record) is
// plain Dart so it can be tested; the bottom of the file is the only part
// that touches the plugin.
// ═══════════════════════════════════════════════════════════════════════

/// AppStorage pref holding the per-date ledger of what was last written.
const String kWeightSyncedPref = 'weightSynced';

/// Same window as the food log, for the same reasons: Health Connect keeps
/// 30 days by default and nobody edits a log older than this. Older dates
/// are neither written nor remembered.
const int kWeightSyncWindowDays = kNutritionSyncWindowDays;

/// Pounds to kilograms, exact by definition. BodyComp logs pounds; the
/// plugin's weight record takes kilograms.
const double kKgPerLb = 0.45359237;

/// What the records for one date would carry, or [isEmpty] when the log is
/// gone and the old records should simply go.
class WeightDay {
  final String date; // 'YYYY-MM-DD'
  final double weightLb;
  final double bf; // fraction 0-1; 0 means no reading
  final bool isEmpty;

  const WeightDay(this.date, this.weightLb, this.bf, {this.isEmpty = false});

  /// The weight as the plugin wants it.
  double get weightKg => weightLb * kKgPerLb;

  /// Body fat only goes out when there is a sane reading. 0 means the log
  /// has none; 1 or more cannot be a body fat and Health Connect would
  /// refuse it anyway.
  bool get hasBodyFat => bf > 0 && bf < 1;

  /// Body fat as Health Connect wants it: percent, 0-100.
  double get bodyFatPercent => bf * 100;

  /// Both values as one string, rounded so float noise does not count as a
  /// change.
  String get stamp => weightStamp(weightLb, bf);

  /// Local midnight of the day.
  DateTime get start {
    final List<int> p = date.split('-').map(int.parse).toList();
    return DateTime(p[0], p[1], p[2]);
  }

  /// The last second of the day: the delete window, so a replace only
  /// touches this date.
  DateTime get end {
    final DateTime s = start;
    return DateTime(s.year, s.month, s.day, 23, 59, 59);
  }

  /// When the records are stamped: local noon. See the header for why.
  DateTime get at {
    final DateTime s = start;
    return DateTime(s.year, s.month, s.day, 12);
  }
}

/// The ledger value for one log.
String weightStamp(double weightLb, double bf) =>
    '${weightLb.toStringAsFixed(2)}|${(bf * 100).toStringAsFixed(2)}';

/// The log for each date that has a usable weight. Should two logs share a
/// date, the later one in the list wins.
Map<String, DailyLog> _byDate(List<DailyLog> logs) {
  final Map<String, DailyLog> out = <String, DailyLog>{};
  for (final DailyLog l in logs) {
    if (l.weight > 0) out[l.date] = l;
  }
  return out;
}

/// A date's log as the records it would become, or null when the date has
/// no usable log.
WeightDay? weightDayFor(List<DailyLog> logs, String date) {
  final DailyLog? l = _byDate(logs)[date];
  if (l == null) return null;
  return WeightDay(date, l.weight, l.bf);
}

/// Which dates need a trip to Health Connect, and what to write for each.
///
/// Every logged date inside the window is a candidate, or only [onlyDates]
/// when given. A date whose stamp matches [written] is skipped. A date in
/// [onlyDates] with no log left but a stamp on record comes back
/// [WeightDay.isEmpty], meaning delete only.
List<WeightDay> weightDaysToSync(
  List<DailyLog> logs, {
  Set<String>? onlyDates,
  required Map<String, String> written,
  required DateTime now,
}) {
  final String floor = nutritionWindowFloor(now, days: kWeightSyncWindowDays);
  final Map<String, DailyLog> byDate = _byDate(logs);
  final Set<String> dates = onlyDates ?? byDate.keys.toSet();
  final List<WeightDay> out = <WeightDay>[];
  for (final String d in dates.toList()..sort()) {
    if (d.compareTo(floor) < 0) continue;
    final DailyLog? l = byDate[d];
    if (l == null) {
      if (written.containsKey(d)) {
        out.add(WeightDay(d, 0, 0, isEmpty: true));
      }
      continue;
    }
    final WeightDay day = WeightDay(d, l.weight, l.bf);
    if (written[d] == day.stamp) continue;
    out.add(day);
  }
  return out;
}

/// Dates whose records differ between two versions of the log: what a save
/// should hand to [syncWeightToHealth] as `onlyDates`.
Set<String> changedWeightDates(List<DailyLog> before, List<DailyLog> after) {
  final Map<String, DailyLog> b = _byDate(before);
  final Map<String, DailyLog> a = _byDate(after);
  final Set<String> out = <String>{};
  for (final String d in <String>{...b.keys, ...a.keys}) {
    final DailyLog? was = b[d];
    final DailyLog? now = a[d];
    if (was == null ||
        now == null ||
        weightStamp(was.weight, was.bf) != weightStamp(now.weight, now.bf)) {
      out.add(d);
    }
  }
  return out;
}

// The ledger is stored exactly like the food one (date → stamp, pruned to
// the same window), so decodeNutritionLedger / encodeNutritionLedger serve
// both.

// ─── The impure half ──────────────────────────────────────────────────

const List<HealthDataType> _types = <HealthDataType>[
  HealthDataType.WEIGHT,
  HealthDataType.BODY_FAT_PERCENTAGE,
];

// Read and write, as nutrition asks: replacing a reading deletes this app's
// own record first, and the nutrition path found that needs READ as well.
// If a delete still reports failure, the date is skipped rather than
// written twice (see below).
const List<HealthDataAccess> _access = <HealthDataAccess>[
  HealthDataAccess.READ_WRITE,
  HealthDataAccess.READ_WRITE,
];

/// Writes each logged date's weight (and body fat, when it has one) to
/// Health Connect, for every date (or only [onlyDates]) inside the window
/// whose values changed since the last write. Never throws; says what it
/// did.
Future<NutritionSyncResult> syncWeightToHealth(
  List<DailyLog> logs, {
  Set<String>? onlyDates,
}) async {
  if (!Platform.isAndroid) {
    return const NutritionSyncResult(NutritionSyncOutcome.notAndroid);
  }
  try {
    final DateTime now = DateTime.now();
    final Map<String, String> written = decodeNutritionLedger(
      AppStorage.getPref(kWeightSyncedPref, ''),
    );
    final List<WeightDay> todo = weightDaysToSync(
      logs,
      onlyDates: onlyDates,
      written: written,
      now: now,
    );
    if (todo.isEmpty) {
      return NutritionSyncResult(
        NutritionSyncOutcome.upToDate,
        ledgerDays: written.length,
      );
    }

    final Health health = Health();
    await health.configure();
    if (!await health.isHealthConnectAvailable()) {
      return const NutritionSyncResult(NutritionSyncOutcome.unavailable);
    }
    if (!await ensureHealthWriteAccess(health, _types, _access)) {
      return const NutritionSyncResult(
        NutritionSyncOutcome.denied,
        kind: 'weight and body fat',
      );
    }

    bool changed = false;
    int wrote = 0;
    int failed = 0;
    for (final WeightDay day in todo) {
      try {
        // Replace whole: whatever this app wrote on the date goes first, so
        // re-syncing never stacks a second reading on the first. The
        // plugin reports a failed delete as false rather than throwing;
        // writing anyway could leave two readings, so the date waits for
        // the next save instead.
        final bool clearedW = await health.delete(
          type: HealthDataType.WEIGHT,
          startTime: day.start,
          endTime: day.end,
        );
        final bool clearedBf = await health.delete(
          type: HealthDataType.BODY_FAT_PERCENTAGE,
          startTime: day.start,
          endTime: day.end,
        );
        if (!clearedW || !clearedBf) {
          failed++;
          continue;
        }
        if (day.isEmpty) {
          written.remove(day.date);
          changed = true;
          continue;
        }
        bool ok = await health.writeHealthData(
          value: day.weightKg,
          unit: HealthDataUnit.KILOGRAM,
          type: HealthDataType.WEIGHT,
          startTime: day.at,
          recordingMethod: RecordingMethod.manual,
        );
        if (ok && day.hasBodyFat) {
          ok = await health.writeHealthData(
            value: day.bodyFatPercent,
            unit: HealthDataUnit.PERCENT,
            type: HealthDataType.BODY_FAT_PERCENTAGE,
            startTime: day.at,
            recordingMethod: RecordingMethod.manual,
          );
        }
        if (!ok) {
          // Unstamped, so the next save deletes and rewrites both.
          failed++;
          continue;
        }
        written[day.date] = day.stamp;
        wrote++;
        changed = true;
      } catch (_) {
        // This date stays unstamped and is tried again next save.
        failed++;
      }
    }
    if (changed) {
      AppStorage.savePref(
        kWeightSyncedPref,
        encodeNutritionLedger(written, now),
      );
    }
    return NutritionSyncResult(
      failed > 0 && wrote == 0
          ? NutritionSyncOutcome.failed
          : NutritionSyncOutcome.wrote,
      wrote: wrote,
      failed: failed,
      ledgerDays: written.length,
    );
  } catch (e) {
    // No Health Connect, no permission, a plugin error: the log is fine.
    return NutritionSyncResult(NutritionSyncOutcome.failed, error: '$e');
  }
}
