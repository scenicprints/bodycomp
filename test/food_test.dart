import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:bodycomp/food.dart';

// A realistic Open Food Facts "nutriments" block (per-100g, OFF's gram units).
Map<String, dynamic> _ground = <String, dynamic>{
  'product_name': 'Ground Beef 80/20',
  'brands': 'Acme',
  'serving_size': '4 oz (113 g)',
  'nutriments': <String, dynamic>{
    'energy-kcal_100g': 254,
    'proteins_100g': 17,
    'fat_100g': 20,
    'carbohydrates_100g': 0,
    'saturated-fat_100g': 7.5,
    'sodium_100g': 0.075, // g -> 75 mg
    'cholesterol_100g': 0.08, // g -> 80 mg
    'calcium_100g': 0.018, // g -> 18 mg
    'iron_100g': 0.0023, // g -> 2.3 mg
    'vitamin-d_100g': 0.0000005, // g -> 0.5 µg
  },
};

Map<String, dynamic> _product(Map<String, dynamic> extra) => <String, dynamic>{
      'product_name': 'Thing',
      'nutriments': <String, dynamic>{'energy-kcal_100g': 40},
      ...extra,
    };

void servingTests() {
  group('Serving size from a scan', () {
    test('uses the numeric serving when the text has no grams', () {
      final FoodTemplate t = OpenFoodFacts.parseProduct(
          _product(<String, dynamic>{
            'serving_size': '1 can (354.9 mL)',
            'serving_quantity': 354.9,
            'serving_quantity_unit': 'ml',
          }),
          '049000028911')!;
      expect(t.servingGrams, closeTo(354.9, 1e-9));
    });
    test('reads mL, fl oz and oz from the text alone', () {
      double? g(String s) => OpenFoodFacts.parseProduct(
              _product(<String, dynamic>{'serving_size': s}), null)!
          .servingGrams;
      expect(g('1 can (354.9 mL)'), closeTo(354.9, 1e-9));
      expect(g('8 fl oz'), closeTo(236.59, 0.01));
      expect(g('1 oz'), closeTo(28.35, 0.01));
      expect(g('2 tbsp (32 g)'), closeTo(32, 1e-9));
      expect(g('1 cup (240ml)'), closeTo(240, 1e-9));
      expect(g('39g'), closeTo(39, 1e-9));
    });
    test('grams win over other units in the same text', () {
      expect(OpenFoodFacts.parseGrams('1 oz (28 g)'), closeTo(28, 1e-9));
    });
    test('does not mistake mg or kg for grams', () {
      expect(OpenFoodFacts.parseGrams('500 mg'), isNull);
      expect(OpenFoodFacts.parseGrams('1 kg'), closeTo(1000, 1e-9));
    });
    test('no serving at all leaves it unknown but keeps the package size', () {
      final FoodTemplate t = OpenFoodFacts.parseProduct(
          _product(<String, dynamic>{
            'quantity': '33.8 oz',
            'product_quantity': 958.2,
            'product_quantity_unit': 'g',
          }),
          '012000161155')!;
      expect(t.servingGrams, isNull);
      expect(t.packageGrams, closeTo(958.2, 1e-9));
      final FoodTemplate back = FoodTemplate.fromJson(t.toJson());
      expect(back.packageGrams, closeTo(958.2, 1e-9));
    });
    test('package size falls back to the quantity text', () {
      final FoodTemplate t = OpenFoodFacts.parseProduct(
          _product(<String, dynamic>{'quantity': '18 oz (510 g)'}), null)!;
      expect(t.packageGrams, closeTo(510, 1e-9));
    });
    test('USDA servings in ounces count', () {
      final FoodTemplate? t = Usda.parseFood(<String, dynamic>{
        'description': 'JERKY',
        'servingSize': 1,
        'servingSizeUnit': 'ONZ',
        'foodNutrients': <Map<String, dynamic>>[
          <String, dynamic>{'nutrientNumber': '208', 'value': 300, 'unitName': 'KCAL'},
          <String, dynamic>{'nutrientNumber': '203', 'value': 30, 'unitName': 'G'},
        ],
      });
      expect(t?.servingGrams, closeTo(28.35, 0.01));
    });
  });
}

void main() {
  rankingTests();
  servingTests();
  group('Open Food Facts parsing', () {
    test('parses macros and converts micronutrient units', () {
      final FoodTemplate? t = OpenFoodFacts.parseProduct(_ground, '123');
      expect(t, isNotNull);
      expect(t!.name, 'Ground Beef 80/20 (Acme)');
      expect(t.kcal100, 254);
      expect(t.protein100, 17);
      expect(t.fat100, 20);
      expect(t.nutrients100['sodium'], closeTo(75, 1e-6));
      expect(t.nutrients100['cholesterol'], closeTo(80, 1e-6));
      expect(t.nutrients100['calcium'], closeTo(18, 1e-6));
      expect(t.nutrients100['iron'], closeTo(2.3, 1e-6));
      expect(t.nutrients100['vitaminD'], closeTo(0.5, 1e-9));
      expect(t.servingGrams, closeTo(113, 1e-6));
    });

    test('scales correctly to a chosen serving in grams', () {
      final FoodTemplate t = OpenFoodFacts.parseProduct(_ground, '123')!;
      final FoodEntry e =
          t.toEntry(id: 'x', date: '2026-06-29', grams: 200, source: 'barcode');
      expect(e.calories, closeTo(508, 1e-6)); // 254 * 2
      expect(e.fat, closeTo(40, 1e-6));
      expect(e.nutrients['sodium'], closeTo(150, 1e-6)); // 75 * 2
      expect(e.serving, '200 g');
    });

    test('falls back from kJ when kcal is absent', () {
      final Map<String, dynamic> kjOnly = <String, dynamic>{
        'product_name': 'Juice',
        'nutriments': <String, dynamic>{'energy_100g': 418.4, 'sugars_100g': 10},
      };
      final FoodTemplate? t = OpenFoodFacts.parseProduct(kjOnly, null);
      expect(t, isNotNull);
      expect(t!.kcal100, closeTo(100, 1e-6)); // 418.4 / 4.184
    });

    test('returns null when there is no calorie data', () {
      final Map<String, dynamic> noCal = <String, dynamic>{
        'product_name': 'Water',
        'nutriments': <String, dynamic>{},
      };
      expect(OpenFoodFacts.parseProduct(noCal, null), isNull);
    });
  });

  group('USDA FoodData Central parsing', () {
    // A foods/search "food" object for raw onion (per 100 g).
    final Map<String, dynamic> onion = <String, dynamic>{
      'description': 'Onions, raw',
      'dataType': 'Foundation',
      'servingSize': 100,
      'servingSizeUnit': 'g',
      'foodNutrients': <dynamic>[
        <String, dynamic>{'nutrientNumber': '208', 'unitName': 'KCAL', 'value': 40},
        <String, dynamic>{'nutrientNumber': '203', 'unitName': 'G', 'value': 1.1},
        <String, dynamic>{'nutrientNumber': '204', 'unitName': 'G', 'value': 0.1},
        <String, dynamic>{'nutrientNumber': '205', 'unitName': 'G', 'value': 9.34},
        <String, dynamic>{'nutrientNumber': '291', 'unitName': 'G', 'value': 1.7},
        <String, dynamic>{'nutrientNumber': '307', 'unitName': 'MG', 'value': 4},
        <String, dynamic>{'nutrientNumber': '401', 'unitName': 'MG', 'value': 7.4},
        <String, dynamic>{'nutrientNumber': '320', 'unitName': 'UG', 'value': 2},
      ],
    };

    test('parses a whole food with correct units', () {
      final FoodTemplate? t = Usda.parseFood(onion);
      expect(t, isNotNull);
      expect(t!.name, 'Onions, raw');
      expect(t.kcal100, 40);
      expect(t.protein100, closeTo(1.1, 1e-9));
      expect(t.carbs100, closeTo(9.34, 1e-9));
      expect(t.nutrients100['fiber'], closeTo(1.7, 1e-9));
      expect(t.nutrients100['sodium'], closeTo(4, 1e-9)); // 4 mg
      expect(t.nutrients100['vitaminC'], closeTo(7.4, 1e-9)); // 7.4 mg
      expect(t.nutrients100['vitaminA'], closeTo(2, 1e-9)); // 2 µg
      expect(t.servingGrams, closeTo(100, 1e-9));
    });

    test('appends brand and keeps barcode for branded foods', () {
      final Map<String, dynamic> branded = <String, dynamic>{
        'description': 'Protein Bar',
        'brandName': 'Acme',
        'gtinUpc': '012345678905',
        'foodNutrients': <dynamic>[
          <String, dynamic>{'nutrientNumber': '208', 'unitName': 'KCAL', 'value': 350},
          <String, dynamic>{'nutrientNumber': '203', 'unitName': 'G', 'value': 30},
        ],
      };
      final FoodTemplate? t = Usda.parseFood(branded, barcode: '012345678905');
      expect(t!.name, 'Protein Bar (Acme)');
      expect(t.barcode, '012345678905');
      expect(t.protein100, 30);
    });

    test('macros without an energy row are kept, energy derived', () {
      // This used to return null — and silently deleted every Foundation
      // food that reports energy as 957/958 instead of 208 (bell peppers).
      final Map<String, dynamic> noCal = <String, dynamic>{
        'description': 'Mystery',
        'foodNutrients': <dynamic>[
          <String, dynamic>{'nutrientNumber': '203', 'unitName': 'G', 'value': 5}
        ],
      };
      final FoodTemplate? t = Usda.parseFood(noCal);
      expect(t, isNotNull);
      expect(t!.kcal100, 20.0); // 5 g protein × 4
    });
  });

  group('search dedupe', () {
    FoodTemplate mk(String n) => FoodTemplate(
        name: n,
        kcal100: 1,
        protein100: 0,
        fat100: 0,
        carbs100: 0,
        nutrients100: <String, double>{});

    test('collapses near-identical names and caps the count', () {
      final List<FoodTemplate> out = FoodLookup.dedupe(<FoodTemplate>[
        mk('Onion'),
        mk('onion'),
        mk('Onion, raw'),
        mk('Onion'),
      ], cap: 10);
      expect(out.length, 2); // "onion" collapses, "onion, raw" distinct
      expect(FoodLookup.dedupe(<FoodTemplate>[mk('a'), mk('b'), mk('c')], cap: 2)
          .length, 2);
    });
  });

  group('meal maker', () {
    FoodTemplate ft(String n, double kcal, double p, double f, double c) =>
        FoodTemplate(
            name: n,
            kcal100: kcal,
            protein100: p,
            fat100: f,
            carbs100: c,
            nutrients100: <String, double>{'fiber': 1});
    Meal meal() => Meal(id: 'm', name: 'Rice & Chicken', ingredients: <MealIngredient>[
          MealIngredient(food: ft('Rice', 130, 2.7, 0.3, 28), rawGrams: 200),
          MealIngredient(food: ft('Chicken', 165, 31, 3.6, 0), rawGrams: 150),
        ]);

    test('cooking yields by name; default 1.0 for unknown', () {
      expect(cookingYield('White Rice'), 2.7);
      expect(cookingYield('Chicken Breast, raw'), 0.70);
      expect(cookingYield('Mystery Glop'), 1.0);
    });

    test('totals: calories from raw, cooked weight from yields', () {
      final Meal m = meal(); // rice yield 2.7, chicken 0.75
      expect(m.totalGrams, 350); // raw
      expect(m.cookedTotalGrams, closeTo(652.5, 1e-6)); // 540 + 112.5
      expect(m.calories, closeTo(507.5, 1e-6)); // conserved
      expect(m.protein, closeTo(51.9, 1e-6));
      expect(m.nutrients['fiber'], closeTo(3.5, 1e-6));
    });

    test('portion by calories → cooked grams to weigh + cooked breakdown', () {
      final MealPortion pr = MealMath.byCalories(meal(), 253.75);
      expect(pr.fraction, closeTo(0.5, 1e-9));
      expect(pr.grams, closeTo(326.25, 1e-6)); // half the cooked weight
      expect(pr.protein, closeTo(25.95, 1e-6));
      expect(pr.breakdown[0].grams, closeTo(270, 1e-6)); // rice cooked
      expect(pr.breakdown[1].grams, closeTo(56.25, 1e-6)); // chicken cooked
    });

    test('portion by cooked grams gives the calories', () {
      expect(MealMath.byCookedGrams(meal(), 326.25).calories,
          closeTo(253.75, 1e-6));
    });

    test('editable yield changes only cooked weight, not calories', () {
      final Meal m = meal();
      final Meal m2 = m.copyWith(ingredients: <MealIngredient>[
        m.ingredients[0].copyWith(yieldFactor: 1.0), // rice no longer swells
        m.ingredients[1],
      ]);
      expect(m2.calories, closeTo(m.calories, 1e-6)); // unchanged
      expect(m2.cookedTotalGrams, closeTo(312.5, 1e-6)); // 200 + 112.5
    });

    test('round-trips through JSON (yield + timestamp preserved)', () {
      final Meal src = meal().copyWith(createdAtMs: 1700000000000);
      final Meal back = Meal.fromJson(
          jsonDecode(jsonEncode(src.toJson())) as Map<String, dynamic>);
      expect(back.cookedTotalGrams, closeTo(652.5, 1e-6));
      expect(back.createdAtMs, 1700000000000);
      expect(back.ingredients[0].yieldFactor, 2.7);
    });
  });

  group('day rollups', () {
    test('totals and caloriesByDate sum a day across entries', () {
      final List<FoodEntry> foods = <FoodEntry>[
        FoodEntry(
            id: 'a',
            date: '2026-06-29',
            name: 'Eggs',
            serving: '100 g',
            calories: 150,
            protein: 13,
            fat: 11,
            carbs: 1,
            nutrients: <String, double>{'sodium': 140}),
        FoodEntry(
            id: 'b',
            date: '2026-06-29',
            name: 'Toast',
            serving: '50 g',
            calories: 130,
            protein: 4,
            fat: 2,
            carbs: 24,
            nutrients: <String, double>{'fiber': 3, 'sodium': 200}),
        FoodEntry(
            id: 'c',
            date: '2026-06-28',
            name: 'Apple',
            serving: '180 g',
            calories: 95,
            protein: 0,
            fat: 0,
            carbs: 25),
      ];
      final DayTotals d = FoodMath.totals(foods, '2026-06-29');
      expect(d.calories, 280);
      expect(d.protein, 17);
      expect(d.nutrients['sodium'], 340);
      expect(d.nutrients['fiber'], 3);

      final Map<String, double> byDate = FoodMath.caloriesByDate(foods);
      expect(byDate['2026-06-29'], 280);
      expect(byDate['2026-06-28'], 95);
    });
  });
}

// ── search ranking ────────────────────────────────────────────────────────

Map<String, dynamic> _raw(String desc, String dataType, {String? brand}) =>
    <String, dynamic>{
      'description': desc,
      'dataType': dataType,
      if (brand != null) 'brandName': brand,
    };

void rankingTests() {
  group('search ranking (matchScore)', () {
    test('"plantain" — the whole food beats chips beats brands', () {
      final int raw = Usda.matchScore('plantain', _raw('Plantains, raw', 'SR Legacy'));
      final int chips = Usda.matchScore('plantain', _raw('Chips, plantain', 'Survey (FNDDS)'));
      final int branded = Usda.matchScore(
          'plantain', _raw('Plantain Chips Sea Salt', 'Branded', brand: 'Barnana'));
      expect(raw, greaterThan(chips));
      expect(chips, greaterThan(branded));
    });

    test('"onion" — plural head still an exact match', () {
      final int onions = Usda.matchScore('onion', _raw('Onions, raw', 'SR Legacy'));
      final int rings = Usda.matchScore(
          'onion', _raw('Onion rings, breaded, fried', 'Survey (FNDDS)'));
      expect(onions, greaterThan(rings));
      expect(onions, greaterThanOrEqualTo(130));
    });

    test('brand query surfaces the brand above unrelated generics', () {
      final int brand = Usda.matchScore('jennie o',
          _raw('Ground Turkey 93/7', 'Branded', brand: 'Jennie-O'));
      final int generic =
          Usda.matchScore('jennie o', _raw('Turkey, ground, raw', 'SR Legacy'));
      expect(brand, greaterThan(generic));
    });

    test('irrelevant items score zero', () {
      expect(Usda.matchScore('plantain', _raw('Milk, whole', 'SR Legacy')), 0);
    });

    test('"bell peppers" — modifier after the comma still counts as the head',
        () {
      // USDA taxonomy: "Peppers, bell, green, raw". The whole food must
      // outrank a brand that merely starts with "Bell" and any packaged
      // product named bell peppers.
      final int whole = Usda.matchScore(
          'bell peppers', _raw('Peppers, bell, green, raw', 'Foundation'));
      final int brandCoincidence = Usda.matchScore('bell peppers',
          _raw('Chicken Breast Tenders', 'Branded', brand: 'Bell & Evans'));
      final int packaged = Usda.matchScore(
          'bell peppers', _raw('BELL PEPPERS, RED', 'Branded', brand: 'Kroger'));
      final int tacoBell = Usda.matchScore(
          'bell peppers', _raw('TACO BELL, Nachos', 'SR Legacy'));
      final int hotPeppers = Usda.matchScore(
          'bell peppers', _raw('Peppers, hot, raw', 'Survey (FNDDS)'));
      expect(whole, greaterThanOrEqualTo(100));
      expect(whole, greaterThan(brandCoincidence));
      expect(whole, greaterThan(packaged));
      expect(tacoBell, 0);
      expect(hotPeppers, 0);
    });
  });

  group('USDA energy fallbacks (Foundation Foods without nutrient 208)', () {
    Map<String, dynamic> food(List<Map<String, dynamic>> nutrients) =>
        <String, dynamic>{
          'description': 'Peppers, bell, green, raw',
          'dataType': 'Foundation',
          'foodNutrients': nutrients,
        };
    Map<String, dynamic> n(String number, double value, [String unit = 'G']) =>
        <String, dynamic>{'nutrientNumber': number, 'value': value, 'unitName': unit};

    test('the real bell-pepper shape: 957/958 only, no 208 → NOT dropped', () {
      // Mirrors what FDC returns for fdcId 2258588 — Atwater energies present,
      // "Energy" 208 absent. The old parser returned null here.
      final FoodTemplate? t = Usda.parseFood(food(<Map<String, dynamic>>[
        n('203', 0.86),
        n('204', 0.13),
        n('205', 4.71),
        n('957', 20.0, 'KCAL'),
        n('958', 19.0, 'KCAL'),
      ]));
      expect(t, isNotNull);
      expect(t!.kcal100, 20.0); // Atwater general wins over specific
      expect(t.protein100, closeTo(0.86, 1e-9));
    });

    test('208 still wins when present', () {
      final FoodTemplate? t = Usda.parseFood(food(<Map<String, dynamic>>[
        n('208', 25.0, 'KCAL'),
        n('957', 20.0, 'KCAL'),
        n('203', 1.0),
      ]));
      expect(t!.kcal100, 25.0);
    });

    test('no energy row at all → derived from the macros', () {
      final FoodTemplate? t = Usda.parseFood(food(<Map<String, dynamic>>[
        n('203', 10.0),
        n('204', 5.0),
        n('205', 20.0),
      ]));
      expect(t, isNotNull);
      expect(t!.kcal100, closeTo(10 * 4 + 5 * 9 + 20 * 4, 1e-9));
    });

    test('nothing usable at all is still dropped', () {
      expect(Usda.parseFood(food(<Map<String, dynamic>>[n('291', 2.0)])),
          isNull);
    });
  });
}
