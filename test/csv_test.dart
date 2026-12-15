import 'package:flutter_test/flutter_test.dart';
import 'package:vex_vortex/utils/csv.dart';

void main() {
  group('toCsv', () {
    test('CRLF line endings, header first, trailing CRLF', () {
      expect(
          toCsv(['a', 'b'], [
            [1, 2],
            [3, 4],
          ]),
          'a,b\r\n1,2\r\n3,4\r\n');
    });

    test('quotes commas, quotes, CR and LF; doubles quotes', () {
      expect(
          toCsv(['n'], [
            ['a,b'],
            ['say "hi"'],
            ['line\nbreak'],
            ['cr\rhere'],
            ['plain'],
          ]),
          'n\r\n"a,b"\r\n"say ""hi"""\r\n"line\nbreak"\r\n"cr\rhere"\r\nplain\r\n');
    });

    test('header fields are escaped too', () {
      expect(toCsv(['a,b'], const []), '"a,b"\r\n');
    });

    test('null is an empty field', () {
      expect(
          toCsv(['a', 'b', 'c'], [
            [1, null, 3],
          ]),
          'a,b,c\r\n1,,3\r\n');
    });

    test('numbers: ints as is, doubles up to 3 decimals no trailing zeros', () {
      expect(
          toCsv(['v'], [
            [7],
            [-4],
            [12.5],
            [1 / 3],
            [7.0],
            [2.0004],
            [-0.0001],
            [double.nan],
          ]),
          'v\r\n7\r\n-4\r\n12.5\r\n0.333\r\n7\r\n2\r\n0\r\n\r\n');
    });

    test('formula guard prefixes risky strings', () {
      expect(
          toCsv(['v'], [
            ['=SUM(A1)'],
            ['+1+1'],
            ['-cmd'],
            ['@x'],
            ['\tx'],
            ['\rx'],
          ]),
          "v\r\n'=SUM(A1)\r\n'+1+1\r\n'-cmd\r\n'@x\r\n'\tx\r\n\"'\rx\"\r\n");
    });

    test('numeric-looking strings and numbers are left alone', () {
      expect(
          toCsv(['v'], [
            ['-3.2'],
            ['+5'],
            [-3.2],
            ['-'],
            ['safe=ok'],
          ]),
          "v\r\n-3.2\r\n+5\r\n-3.2\r\n'-\r\nsafe=ok\r\n");
    });
  });

  group('csvFileName', () {
    test('slugs the base', () {
      expect(csvFileName('Kalahari HS Signature - Rankings'),
          'kalahari-hs-signature-rankings.csv');
    });
    test('collapses and trims dashes', () {
      expect(csvFileName('  --A!!B--  '), 'a-b.csv');
    });
    test('caps at 60 characters before the suffix', () {
      final name = csvFileName('x' * 100);
      expect(name.length, 60 + 4);
      expect(name.endsWith('.csv'), isTrue);
    });
    test('empty falls back', () {
      expect(csvFileName('!!!'), 'export.csv');
    });
  });
}
