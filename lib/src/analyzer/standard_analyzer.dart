import 'text_analyzer.dart';
import 'token.dart';

/// Standard analyzer that lowercases, extracts Unicode word tokens, removes
/// punctuation and stop words, and optionally applies English stemming and
/// synonym expansion while tracking token positions and character offsets.
class StandardAnalyzer implements TextAnalyzer {
  /// Common English stop words.
  static const Set<String> defaultStopWords = {
    'a',
    'an',
    'and',
    'are',
    'as',
    'at',
    'be',
    'but',
    'by',
    'for',
    'if',
    'in',
    'into',
    'is',
    'it',
    'no',
    'not',
    'of',
    'on',
    'or',
    'such',
    'that',
    'the',
    'their',
    'then',
    'there',
    'these',
    'they',
    'this',
    'to',
    'was',
    'will',
    'with',
  };

  final bool lowercase;
  final Set<String> stopWords;
  final bool removeStopWords;

  /// Enables lightweight English suffix stemming (e.g. `"running"` -> `"run"`,
  /// `"batteries"` -> `"batteri"` / `"battery"` -> `"batteri"`).
  final bool enableStemming;

  /// Optional synonym expansions (e.g. `{'laptop': ['notebook', 'ultrabook']}`).
  /// Expanded variants share the same token [Token.position] so phrase queries
  /// remain position-accurate.
  final Map<String, List<String>> synonyms;

  // Matches sequences of alphanumeric characters and underscores/digits.
  // Supports Unicode word characters where possible.
  static final RegExp _wordPattern = RegExp(r"[\p{L}\p{N}]+", unicode: true);

  const StandardAnalyzer({
    this.lowercase = true,
    this.stopWords = defaultStopWords,
    this.removeStopWords = true,
    this.enableStemming = false,
    this.synonyms = const {},
  });

  /// Lightweight deterministic English stemmer preserving short & technical words.
  static String stemEnglish(String word) {
    if (word.length < 4) return word;

    // Protect common technical/product endings like "macos", "ios", "plus", "class", "series"
    if (word.endsWith('ss') ||
        word.endsWith('us') ||
        word.endsWith('is') ||
        word.endsWith('os')) {
      return word;
    }

    var s = word;

    // Step 1: Plurals & -ies / -ied
    if (s.endsWith('sses') && s.length > 5) {
      s = s.substring(0, s.length - 2);
    } else if (s.endsWith('ies') && s.length > 4) {
      s = '${s.substring(0, s.length - 3)}i';
    } else if (s.endsWith('ied') && s.length > 4) {
      s = '${s.substring(0, s.length - 3)}i';
    } else if ((s.endsWith('ches') ||
            s.endsWith('shes') ||
            s.endsWith('xes') ||
            s.endsWith('zes')) &&
        s.length > 5) {
      s = s.substring(0, s.length - 2);
    } else if (s.endsWith('s') && !s.endsWith('es') && s.length >= 4) {
      s = s.substring(0, s.length - 1);
    } else if (s.endsWith('es') && s.length > 4) {
      // e.g. "searches" -> "search", "phones" -> "phone" (keep 'e' if CVCe? simpler: drop 's')
      final withoutS = s.substring(0, s.length - 1);
      if (withoutS.endsWith('e') && withoutS.length >= 4) {
        s = withoutS;
      }
    }

    // Step 2: -ing / -ed inflection trimming
    if (s.endsWith('ing') && s.length > 5) {
      s = _trimDoubleConsonant(s.substring(0, s.length - 3));
    } else if (s.endsWith('ed') && s.length > 4) {
      s = _trimDoubleConsonant(s.substring(0, s.length - 2));
    }

    // Step 3: Trailing 'y' -> 'i' so "battery" & "batteries" unify to "batteri"
    if (s.endsWith('y') &&
        s.length > 3 &&
        !_isVowel(s.codeUnitAt(s.length - 2))) {
      s = '${s.substring(0, s.length - 1)}i';
    }

    return s;
  }

  static bool _isVowel(int codeUnit) {
    return codeUnit == 97 || // a
        codeUnit == 101 || // e
        codeUnit == 105 || // i
        codeUnit == 111 || // o
        codeUnit == 117; // u
  }

  static String _trimDoubleConsonant(String stem) {
    if (stem.length < 3) return stem;
    final last = stem.codeUnitAt(stem.length - 1);
    final prev = stem.codeUnitAt(stem.length - 2);
    if (last == prev &&
        !_isVowel(last) &&
        last != 108 && // keep 'll' (e.g. calling -> call)
        last != 115 && // keep 'ss'
        last != 122) {
      return stem.substring(0, stem.length - 1);
    }
    return stem;
  }

  String _normalize(String raw) {
    final cased = lowercase ? raw.toLowerCase() : raw;
    return enableStemming ? stemEnglish(cased) : cased;
  }

  List<String>? _lookupSynonyms(String rawLower, String normalized) {
    if (synonyms.isEmpty) return null;
    final direct = synonyms[rawLower] ?? synonyms[normalized];
    if (direct != null) return direct;
    if (!lowercase) return null;
    for (final entry in synonyms.entries) {
      final k = entry.key.toLowerCase();
      if (k == rawLower || k == normalized) {
        return entry.value;
      }
    }
    return null;
  }

  @override
  List<Token> analyze(String text) {
    if (text.isEmpty) return const [];

    final tokens = <Token>[];
    int currentPosition = 0;

    final matches = _wordPattern.allMatches(text);
    for (final match in matches) {
      final rawWord = match.group(0)!;
      final cased = lowercase ? rawWord.toLowerCase() : rawWord;

      if (removeStopWords && stopWords.contains(cased)) {
        continue;
      }

      final primaryTerm = _normalize(rawWord);
      final pos = currentPosition++;

      tokens.add(
        Token(
          term: primaryTerm,
          position: pos,
          startOffset: match.start,
          endOffset: match.end,
        ),
      );

      final synList = _lookupSynonyms(rawWord.toLowerCase(), primaryTerm);
      if (synList != null && synList.isNotEmpty) {
        final seenAtPos = <String>{primaryTerm};
        for (final syn in synList) {
          final trimmed = syn.trim();
          if (trimmed.isEmpty) continue;
          final normalizedSyn = _normalize(trimmed);
          if (normalizedSyn.isEmpty || !seenAtPos.add(normalizedSyn)) continue;
          tokens.add(
            Token(
              term: normalizedSyn,
              position: pos,
              startOffset: match.start,
              endOffset: match.end,
            ),
          );
        }
      }
    }

    return tokens;
  }
}
