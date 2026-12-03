import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/utils/fuzzy.dart';

void main() {
  group('Fuzzy.score', () {
    test('an exact phrase scores 1', () {
      expect(Fuzzy.score('lobstah bowl', 'The Lobstah Bowl Signature'), 1);
    });

    test('"lobster" finds the Lobstah Bowl (two edits on a long word)', () {
      expect(Fuzzy.score('lobster', 'The Lobstah Bowl: VEX V5 Signature'),
          greaterThan(0.55));
      expect(Fuzzy.score('lobster bowl', 'The Lobstah Bowl'),
          greaterThan(0.55));
    });

    test('one-edit typos still match, as before', () {
      expect(Fuzzy.score('tournement', 'Regional Tournament'),
          greaterThan(0.55));
      expect(Fuzzy.score('chmpions', 'State Champions'), greaterThan(0.55));
    });

    test('short words stay strict (no 2-edit matches under 7 letters)', () {
      expect(Fuzzy.score('robot', 'Robotics Showcase'), 1); // substring
      expect(Fuzzy.score('bawls', 'Lobstah Bowl'), 0); // 2 edits, 5 letters
    });

    test('a short word is never matched two edits away, even with a shared start',
        () {
      // "carbn" is one edit from "Carbon" but two from "Career" and three from
      // "Carrots"; all three share the prefix "car". Only the first may match.
      expect(Fuzzy.score('carbn', 'Carbon'), greaterThan(0.55));
      expect(Fuzzy.score('carbn', 'Career Academy'), 0);
      expect(Fuzzy.score('carbn', 'Golden Carrots'), 0);
    });

    test('two-edit tolerance does not drag in look-alike words', () {
      // "Wooster" and "Monster" are each two letters from "lobster" but start
      // differently — they were burying the real Lobstah Bowl in results.
      expect(Fuzzy.score('lobster', 'Triway High School, Wooster, Ohio'), 0);
      expect(Fuzzy.score('lobster', 'Monster Mash V5 Competition'), 0);
    });

    test('a closer typo outranks a looser one', () {
      final oneEdit = Fuzzy.score('lobstar', 'The Lobster Bowl');
      final twoEdit = Fuzzy.score('lobster', 'The Lobstah Bowl');
      expect(oneEdit, greaterThan(twoEdit));
      expect(twoEdit, greaterThan(0.55));
    });

    test('unrelated words do not match', () {
      expect(Fuzzy.score('lobster', 'Mall of America Signature'), 0);
      expect(Fuzzy.score('programming', 'Skills Championship'), 0);
    });
  });

  group('Fuzzy.filter (leaderboard search)', () {
    // (number, name, school) — the fields a board row is searched by.
    const teams = <(String, String?, String?)>[
      ('1698V', "Ada's Automatons", 'Lovelace High School'),
      ('2676A', 'Gear Heads', 'Babbage Academy'),
      ('9364B', null, null), // a team whose record never loaded
      ('16A', 'Sixteen Amps', 'Ohm Prep'),
    ];
    Iterable<String?> fields((String, String?, String?) t) =>
        [t.$1, t.$2, t.$3];
    List<String> hits(String q) =>
        Fuzzy.filter(teams, q, fields).map((t) => t.$1).toList();

    test('a blank query keeps every row, in order', () {
      expect(hits(''), ['1698V', '2676A', '9364B', '16A']);
      expect(hits('   '), ['1698V', '2676A', '9364B', '16A']);
      // Punctuation alone normalises to nothing.
      expect(hits('-'), ['1698V', '2676A', '9364B', '16A']);
    });

    test('matches stay in board order, not relevance order', () {
      // "16" is inside 1698V and a prefix of 16A; neither outranks the other.
      expect(hits('16'), ['1698V', '16A']);
    });

    test('finds a team by number, name or school, case-insensitively', () {
      expect(hits('2676a'), ['2676A']);
      expect(hits('GEAR'), ['2676A']);
      expect(hits('babbage'), ['2676A']);
      expect(hits('lovelace high'), ['1698V']);
    });

    test('a query may span the number and the name', () {
      expect(hits('1698v ada'), ['1698V']);
      expect(hits('ada 1698'), ['1698V']);
    });

    test('forgives a typo in a name', () {
      expect(hits('automatns'), ['1698V']); // one letter short
      expect(hits('babage'), ['2676A']);
    });

    test('an extra unrelated word rules a row out', () {
      expect(hits('1698v zebra'), isEmpty);
    });

    test('nothing matches a row across the seam between two fields', () {
      // "1698V" + "Ada's…" would read "va" if the fields were glued together.
      expect(hits('va'), isEmpty);
    });

    test('rows with missing fields are searched by the rest', () {
      expect(hits('9364'), ['9364B']);
      expect(hits('9364b nonsense'), isEmpty);
    });

    test('no matches is an empty list, not an error', () {
      expect(hits('zzzzzz'), isEmpty);
    });
  });
}
