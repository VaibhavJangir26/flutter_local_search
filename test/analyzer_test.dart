import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_local_search/src/analyzer/standard_analyzer.dart';

void main() {
  group('StandardAnalyzer', () {
    const analyzer = StandardAnalyzer();

    test('tokenizes and lowercases text', () {
      final tokens = analyzer.analyze('iPhone 15 Pro Max!');
      expect(tokens.map((t) => t.term).toList(), [
        'iphone',
        '15',
        'pro',
        'max',
      ]);
      expect(tokens[0].position, 0);
      expect(tokens[1].position, 1);
      expect(tokens[2].position, 2);
      expect(tokens[3].position, 3);
    });

    test('preserves correct character offsets for highlighting', () {
      const input = 'Hello World';
      final tokens = analyzer.analyze(input);
      expect(tokens.length, 2);
      expect(tokens[0].startOffset, 0);
      expect(tokens[0].endOffset, 5);
      expect(
        input.substring(tokens[0].startOffset, tokens[0].endOffset),
        'Hello',
      );

      expect(tokens[1].startOffset, 6);
      expect(tokens[1].endOffset, 11);
      expect(
        input.substring(tokens[1].startOffset, tokens[1].endOffset),
        'World',
      );
    });

    test('removes stop words by default', () {
      final tokens = analyzer.analyze('This is a great laptop with fast speed');
      // 'this', 'is', 'a', 'with' are stop words
      expect(tokens.map((t) => t.term).toList(), [
        'great',
        'laptop',
        'fast',
        'speed',
      ]);
    });

    test('handles empty or punctuation-only strings cleanly', () {
      expect(analyzer.analyze(''), isEmpty);
      expect(analyzer.analyze('   ... ,,, !!! ???   '), isEmpty);
    });

    test(
      'optional English stemming normalizes inflections without corrupting tech terms',
      () {
        const stemmed = StandardAnalyzer(enableStemming: true);

        final tokens = stemmed.analyze(
          'Running searches for batteries and phones on macOS iOS Linux',
        );
        final terms = tokens.map((t) => t.term).toList();
        expect(terms, containsAll(['run', 'search', 'batteri', 'phone']));
        expect(terms, containsAll(['macos', 'ios', 'linux']));

        // Singular & plural unify to the exact same stem
        expect(
          stemmed.analyze('Battery').first.term,
          stemmed.analyze('batteries').first.term,
        );
        expect(
          stemmed.analyze('runs').first.term,
          stemmed.analyze('running').first.term,
        );
      },
    );

    test(
      'optional synonym expansion shares token positions for phrase queries',
      () {
        const synAnalyzer = StandardAnalyzer(
          enableStemming: true,
          synonyms: {
            'laptop': ['notebook', 'ultrabook'],
            'js': ['javascript'],
          },
        );

        final tokens = synAnalyzer.analyze('Fast laptop');
        // 'fast' at pos 0, 'laptop' + 'notebook' + 'ultrabook' all at pos 1
        expect(tokens[0].term, 'fast');
        expect(tokens[0].position, 0);

        final pos1Terms = tokens
            .where((t) => t.position == 1)
            .map((t) => t.term);
        expect(pos1Terms, containsAll(['laptop', 'notebook', 'ultrabook']));
      },
    );

    test(
      'optional English stemming normalizes inflections without corrupting tech terms',
      () {
        const stemmed = StandardAnalyzer(enableStemming: true);

        final tokens = stemmed.analyze(
          'Running searches for batteries and phones on macOS iOS Linux',
        );
        final terms = tokens.map((t) => t.term).toList();
        expect(terms, containsAll(['run', 'search', 'batteri', 'phone']));
        expect(terms, containsAll(['macos', 'ios', 'linux']));

        // Singular & plural unify to the exact same stem
        expect(
          stemmed.analyze('Battery').first.term,
          stemmed.analyze('batteries').first.term,
        );
        expect(
          stemmed.analyze('runs').first.term,
          stemmed.analyze('running').first.term,
        );
      },
    );

    test(
      'optional synonym expansion shares token positions for phrase queries',
      () {
        const synAnalyzer = StandardAnalyzer(
          enableStemming: true,
          synonyms: {
            'laptop': ['notebook', 'ultrabook'],
            'js': ['javascript'],
          },
        );

        final tokens = synAnalyzer.analyze('Fast laptop');
        // 'fast' at pos 0, 'laptop' + 'notebook' + 'ultrabook' all at pos 1
        expect(tokens[0].term, 'fast');
        expect(tokens[0].position, 0);

        final pos1Terms = tokens
            .where((t) => t.position == 1)
            .map((t) => t.term);
        expect(pos1Terms, containsAll(['laptop', 'notebook', 'ultrabook']));
      },
    );

    test(
      'optional diacritic folding normalizes Latin accents without affecting ASCII',
      () {
        const folded = StandardAnalyzer(
          normalizeDiacritics: true,
          enableStemming: true,
          synonyms: {
            'résumé': ['cv'],
          },
        );

        final tokens = folded.analyze('Café Résumé naïve São Paulo Straße');
        final terms = tokens.map((t) => t.term).toList();
        expect(
          terms,
          containsAll([
            'cafe',
            'resume',
            'cv',
            'naive',
            'sao',
            'paulo',
            'strasse',
          ]),
        );

        // Default analyzer keeps original Unicode untouched for backward compatibility
        expect(analyzer.analyze('Café').first.term, 'café');

        // Pure ASCII fast path returns identical string instance
        expect(StandardAnalyzer.foldDiacritics('flutter'), 'flutter');
      },
    );

    test('optional diacritic folding normalizes Latin accents without affecting ASCII',
        () {
      const folded = StandardAnalyzer(
        normalizeDiacritics: true,
        enableStemming: true,
        synonyms: {
          'résumé': ['cv'],
        },
      );

      final tokens = folded.analyze('Café Résumé naïve São Paulo Straße');
      final terms = tokens.map((t) => t.term).toList();
      expect(
        terms,
        containsAll(['cafe', 'resume', 'cv', 'naive', 'sao', 'paulo', 'strasse']),
      );

      // Default analyzer keeps original Unicode untouched for backward compatibility
      expect(analyzer.analyze('Café').first.term, 'café');

      // Pure ASCII fast path returns identical string instance
      expect(StandardAnalyzer.foldDiacritics('flutter'), 'flutter');
    });
  });
}
