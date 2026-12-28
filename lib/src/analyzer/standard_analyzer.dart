import 'text_analyzer.dart';
import 'token.dart';

/// Standard analyzer that lowercases, extracts Unicode word tokens, removes
/// punctuation and stop words, and optionally applies diacritic/accent folding,
/// English stemming, and synonym expansion while tracking token positions and
/// character offsets.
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

  /// Latin accented character folding table (covers Latin-1 Supplement and
  /// common Latin Extended-A characters in lowercase and uppercase forms).
  static const Map<int, String> _diacriticMap = {
    // a
    0x00E0: 'a', 0x00E1: 'a', 0x00E2: 'a', 0x00E3: 'a', 0x00E4: 'a',
    0x00E5: 'a', 0x0101: 'a', 0x0103: 'a', 0x0105: 'a',
    0x00C0: 'A', 0x00C1: 'A', 0x00C2: 'A', 0x00C3: 'A', 0x00C4: 'A',
    0x00C5: 'A', 0x0100: 'A', 0x0102: 'A', 0x0104: 'A',
    // ae
    0x00E6: 'ae', 0x00C6: 'AE',
    // c
    0x00E7: 'c', 0x0107: 'c', 0x0109: 'c', 0x010B: 'c', 0x010D: 'c',
    0x00C7: 'C', 0x0106: 'C', 0x0108: 'C', 0x010A: 'C', 0x010C: 'C',
    // d
    0x010F: 'd', 0x0111: 'd', 0x010E: 'D', 0x0110: 'D',
    // e
    0x00E8: 'e', 0x00E9: 'e', 0x00EA: 'e', 0x00EB: 'e', 0x0113: 'e',
    0x0115: 'e', 0x0117: 'e', 0x0119: 'e', 0x011B: 'e',
    0x00C8: 'E', 0x00C9: 'E', 0x00CA: 'E', 0x00CB: 'E', 0x0112: 'E',
    0x0114: 'E', 0x0116: 'E', 0x0118: 'E', 0x011A: 'E',
    // g
    0x011D: 'g', 0x011F: 'g', 0x0121: 'g', 0x0123: 'g',
    0x011C: 'G', 0x011E: 'G', 0x0120: 'G', 0x0122: 'G',
    // h
    0x0125: 'h', 0x0127: 'h', 0x0124: 'H', 0x0126: 'H',
    // i
    0x00EC: 'i', 0x00ED: 'i', 0x00EE: 'i', 0x00EF: 'i', 0x0129: 'i',
    0x012B: 'i', 0x012D: 'i', 0x012F: 'i', 0x0131: 'i',
    0x00CC: 'I', 0x00CD: 'I', 0x00CE: 'I', 0x00CF: 'I', 0x0128: 'I',
    0x012A: 'I', 0x012C: 'I', 0x012E: 'I', 0x0130: 'I',
    // j
    0x0135: 'j', 0x0134: 'J',
    // k
    0x0137: 'k', 0x0136: 'K',
    // l
    0x013A: 'l', 0x013C: 'l', 0x013E: 'l', 0x0140: 'l', 0x0142: 'l',
    0x0139: 'L', 0x013B: 'L', 0x013D: 'L', 0x013F: 'L', 0x0141: 'L',
    // n
    0x00F1: 'n', 0x0144: 'n', 0x0146: 'n', 0x0148: 'n',
    0x00D1: 'N', 0x0143: 'N', 0x0145: 'N', 0x0147: 'N',
    // o
    0x00F2: 'o', 0x00F3: 'o', 0x00F4: 'o', 0x00F5: 'o', 0x00F6: 'o',
    0x00F8: 'o', 0x014D: 'o', 0x014F: 'o', 0x0151: 'o',
    0x00D2: 'O', 0x00D3: 'O', 0x00D4: 'O', 0x00D5: 'O', 0x00D6: 'O',
    0x00D8: 'O', 0x014C: 'O', 0x014E: 'O', 0x0150: 'O',
    // oe
    0x0153: 'oe', 0x0152: 'OE',
    // r
    0x0155: 'r', 0x0157: 'r', 0x0159: 'r',
    0x0154: 'R', 0x0156: 'R', 0x0158: 'R',
    // s
    0x015B: 's', 0x015D: 's', 0x015F: 's', 0x0161: 's', 0x00DF: 'ss',
    0x015A: 'S', 0x015C: 'S', 0x015E: 'S', 0x0160: 'S',
    // t
    0x0163: 't', 0x0165: 't', 0x0167: 't',
    0x0162: 'T', 0x0164: 'T', 0x0166: 'T',
    // u
    0x00F9: 'u', 0x00FA: 'u', 0x00FB: 'u', 0x00FC: 'u', 0x0169: 'u',
    0x016B: 'u', 0x016D: 'u', 0x016F: 'u', 0x0171: 'u', 0x0173: 'u',
    0x00D9: 'U', 0x00DA: 'U', 0x00DB: 'U', 0x00DC: 'U', 0x0168: 'U',
    0x016A: 'U', 0x016C: 'U', 0x016E: 'U', 0x0170: 'U', 0x0172: 'U',
    // w
    0x0175: 'w', 0x0174: 'W',
    // y
    0x00FD: 'y', 0x00FF: 'y', 0x0177: 'y',
    0x00DD: 'Y', 0x0178: 'Y', 0x0176: 'Y',
    // z
    0x017A: 'z', 0x017C: 'z', 0x017E: 'z',
    0x0179: 'Z', 0x017B: 'Z', 0x017D: 'Z',
  };

  final bool lowercase;
  final Set<String> stopWords;
  final bool removeStopWords;

  /// Folds common Latin accents and diacritics to plain ASCII equivalents
  /// (e.g. `"café"` -> `"cafe"`, `"résumé"` -> `"resume"`, `"naïve"` -> `"naive"`).
  final bool normalizeDiacritics;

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
    this.normalizeDiacritics = false,
    this.enableStemming = false,
    this.synonyms = const {},
  });

  /// Replaces common accented Latin letters with ASCII equivalents.
  /// Fast-paths pure ASCII strings with zero allocations.
  static String foldDiacritics(String input) {
    var hasNonAscii = false;
    for (int i = 0; i < input.length; i++) {
      if (input.codeUnitAt(i) >= 0x80) {
        hasNonAscii = true;
        break;
      }
    }
    if (!hasNonAscii) return input;

    final buffer = StringBuffer();
    for (int i = 0; i < input.length; i++) {
      final code = input.codeUnitAt(i);
      final mapped = _diacriticMap[code];
      if (mapped != null) {
        buffer.write(mapped);
      } else {
        buffer.writeCharCode(code);
      }
    }
    return buffer.toString();
  }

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
    var value = lowercase ? raw.toLowerCase() : raw;
    if (normalizeDiacritics) {
      value = foldDiacritics(value);
    }
    return enableStemming ? stemEnglish(value) : value;
  }

  List<String>? _lookupSynonyms(String rawLower, String normalized) {
    if (synonyms.isEmpty) return null;
    final direct = synonyms[rawLower] ?? synonyms[normalized];
    if (direct != null) return direct;
    if (!lowercase) return null;
    for (final entry in synonyms.entries) {
      var k = entry.key.toLowerCase();
      if (normalizeDiacritics) k = foldDiacritics(k);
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
      var cased = lowercase ? rawWord.toLowerCase() : rawWord;
      if (normalizeDiacritics) {
        cased = foldDiacritics(cased);
      }

      if (removeStopWords && stopWords.contains(cased)) {
        continue;
      }

      final primaryTerm = enableStemming ? stemEnglish(cased) : cased;
      final pos = currentPosition++;

      tokens.add(
        Token(
          term: primaryTerm,
          position: pos,
          startOffset: match.start,
          endOffset: match.end,
        ),
      );

      final synList = _lookupSynonyms(cased, primaryTerm);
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
