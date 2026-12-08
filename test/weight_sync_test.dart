import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:bodycomp/main.dart';
import 'package:bodycomp/nutrition_sync.dart';
import 'package:bodycomp/weight_sync.dart';

// A fixed "now" so the 60-day window is the same every run.
final DateTime _now = DateTime(2026, 6, 30, 14, 5);

DailyLog _log(String date, double weight, double bf) =>
    DailyLog(date: date, weight: weight, bf: bf);

final List<DailyLog> _logs = <DailyLog>[
  _log('2026-06-28', 186.0, 0.225),
  _log('2026-06-29', 185.4, 0.22),
  // No body fat reading that day.
  _log('2026-06-27', 186.6, 0),
  // 61 days before 2026-06-30: outside the window.
  _log('2026-04-30', 195.0, 0.25),
  // Exactly 60 days before: the first date still inside.
  _log('2026-05-01', 194.2, 0.248),
];

void main() {
  group('per-date records', () {
    test('pounds go out as kilograms, body fat as percent', () {
      final WeightDay d = weightDayFor(_logs, '2026-06-29')!;
      expect(d.weightLb, 185.4);
      expect(d.weightKg, closeTo(84.0960254, 1e-6));
      expect(d.hasBodyFat, isTrue);
      expect(d.bodyFatPercent, closeTo(22.0, 1e-9));
      expect(kKgPerLb, 0.45359237);
      expect(
        const WeightDay('2026-06-29', 100, 0).weightKg,
        closeTo(45.359237, 1e-9),
      );
    });

    test('body fat is skipped when the log has none, or a nonsense one', () {
      expect(weightDayFor(_logs, '2026-06-27')!.hasBodyFat, isFalse);
      expect(const WeightDay('2026-06-27', 180, 1.0).hasBodyFat, isFalse);
      expect(const WeightDay('2026-06-27', 180, -0.1).hasBodyFat, isFalse);
    });

    test('stamped at local noon, deleted across the whole local day', () {
      final WeightDay d = weightDayFor(_logs, '2026-06-29')!;
      expect(d.at, DateTime(2026, 6, 29, 12));
      expect(d.start, DateTime(2026, 6, 29));
      expect(d.end, DateTime(2026, 6, 29, 23, 59, 59));
      expect(d.at.isAfter(d.start) && d.at.isBefore(d.end), isTrue);
    });

    test('a date with no log, or a zero weight, has no records', () {
      expect(weightDayFor(_logs, '2026-06-26'), isNull);
      expect(
        weightDayFor(<DailyLog>[_log('2026-06-26', 0, 0.2)], '2026-06-26'),
        isNull,
      );
    });

    test('stamp rounds so float noise is not a change', () {
      expect(weightStamp(185.4000000001, 0.22), '185.40|22.00');
      expect(weightStamp(185.4, 0.2200000001), weightStamp(185.4, 0.22));
      expect(weightDayFor(_logs, '2026-06-27')!.stamp, '186.60|0.00');
    });
  });

  group('which dates need syncing', () {
    test('every logged date inside the window when nothing is written', () {
      final List<WeightDay> todo = weightDaysToSync(
        _logs,
        written: <String, String>{},
        now: _now,
      );
      expect(todo.map((WeightDay d) => d.date).toList(), <String>[
        '2026-05-01',
        '2026-06-27',
        '2026-06-28',
        '2026-06-29',
      ]);
      expect(todo.every((WeightDay d) => !d.isEmpty), isTrue);
    });

    test('skips a date whose stamp matches, keeps one that moved', () {
      final List<WeightDay> todo = weightDaysToSync(
        _logs,
        written: <String, String>{
          '2026-06-29': '185.40|22.00', // current
          '2026-06-28': '186.00|23.00', // body fat moved
          '2026-06-27': '186.60|0.00', // current
          '2026-05-01': '194.20|24.80', // current
        },
        now: _now,
      );
      expect(todo.map((WeightDay d) => d.date).toList(), <String>[
        '2026-06-28',
      ]);
      expect(todo.single.bf, 0.225);
    });

    test('onlyDates narrows the sweep', () {
      final List<WeightDay> todo = weightDaysToSync(
        _logs,
        onlyDates: <String>{'2026-06-28'},
        written: <String, String>{},
        now: _now,
      );
      expect(todo.map((WeightDay d) => d.date).toList(), <String>[
        '2026-06-28',
      ]);
    });

    test('a date outside the window is never synced, even when asked', () {
      final List<WeightDay> todo = weightDaysToSync(
        _logs,
        onlyDates: <String>{'2026-04-30'},
        written: <String, String>{},
        now: _now,
      );
      expect(todo, isEmpty);
    });

    test('a deleted log is a delete only when something was written', () {
      final List<WeightDay> gone = weightDaysToSync(
        _logs,
        onlyDates: <String>{'2026-06-26'},
        written: <String, String>{'2026-06-26': '187.00|22.50'},
        now: _now,
      );
      expect(gone.single.date, '2026-06-26');
      expect(gone.single.isEmpty, isTrue);

      final List<WeightDay> never = weightDaysToSync(
        _logs,
        onlyDates: <String>{'2026-06-26'},
        written: <String, String>{},
        now: _now,
      );
      expect(never, isEmpty);
    });
  });

  group('changed dates between saves', () {
    test('an edit, an addition and a removal each flag their date', () {
      final List<DailyLog> after = <DailyLog>[
        _log('2026-06-28', 186.0, 0.225), // unchanged
        _log('2026-06-29', 185.0, 0.22), // weight moved
        _log('2026-06-27', 186.6, 0.23), // body fat added
        _log('2026-04-30', 195.0, 0.25), // unchanged
        // 05-01 deleted.
        _log('2026-06-30', 184.8, 0.219), // new date
      ];
      expect(changedWeightDates(_logs, after), <String>{
        '2026-06-29',
        '2026-06-27',
        '2026-05-01',
        '2026-06-30',
      });
    });

    test('calories alone change nothing', () {
      final List<DailyLog> after = _logs
          .map(
            (DailyLog l) => DailyLog(
              date: l.date,
              weight: l.weight,
              bf: l.bf,
              calories: 2100,
            ),
          )
          .toList();
      expect(changedWeightDates(_logs, after), isEmpty);
    });
  });

  group('ledger', () {
    test('shares the food ledger format and prunes the same window', () {
      final Map<String, String> ledger = <String, String>{
        '2026-06-29': '185.40|22.00',
        '2026-05-01': '194.20|24.80',
        '2026-04-30': '195.00|25.00',
      };
      final String raw = encodeNutritionLedger(ledger, _now);
      final Map<String, dynamic> stored =
          jsonDecode(raw) as Map<String, dynamic>;
      expect(stored.keys.toSet(), <String>{'2026-06-29', '2026-05-01'});
      expect(decodeNutritionLedger(raw), <String, String>{
        '2026-06-29': '185.40|22.00',
        '2026-05-01': '194.20|24.80',
      });
      expect(kWeightSyncedPref, isNot(kNutritionSyncedPref));
    });
  });
}
