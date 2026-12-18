import 'dart:math' as math;

import '../analyzer/text_analyzer.dart';

/// Character span of a matched whole-word term within a source string.
class HighlightMatch {
  /// Normalized matched term text.
  final String term;

  /// Inclusive UTF-16 start character index in the field string.
  final int start;

  /// Exclusive UTF-16 end character index in the field string.
  final int end;

  const HighlightMatch({
    required this.term,
    required this.start,
    required this.end,
  });
}

/// Extracted snippets and structured match positions for a single document field.
class HighlightFieldResult {
  /// Contextual excerpts (with tags applied when highlighting is enabled).
  final List<String> snippets;

  /// Exact whole-word match positions in the original field string.
  final List<HighlightMatch> positions;

  const HighlightFieldResult({
    this.snippets = const [],
    this.positions = const [],
  });
}

/// Extracts contextual snippets and highlights matched terms with configurable tags
/// while respecting word boundaries so partial mid-word substrings are never highlighted.
class Highlighter {
  final String preTag;
  final String postTag;
  final int maxSnippetLength;
  final int maxSnippetsPerField;
  final TextAnalyzer? analyzer;

  static final RegExp _wordPattern = RegExp(r'[\p{L}\p{N}]+', unicode: true);

  const Highlighter({
    this.preTag = '<mark>',
    this.postTag = '</mark>',
    this.maxSnippetLength = 120,
    this.maxSnippetsPerField = 3,
    this.analyzer,
  });

  /// Extracts both contextual [snippets] (optionally tagged) and exact whole-word
  /// match [positions] from [sourceText].
  HighlightFieldResult extract(
    String sourceText,
    Set<String> matchingTerms, {
    bool wrapMatches = true,
  }) {
    if (sourceText.isEmpty) return const HighlightFieldResult();

    final normalizedTerms = matchingTerms
        .map((t) => t.toLowerCase())
        .where((t) => t.isNotEmpty)
        .toSet();

    if (normalizedTerms.isEmpty) {
      // No keyword terms (e.g., filter-only query): return clean leading excerpt if requested
      final trimmedEnd = math.min(sourceText.length, maxSnippetLength);
      final leading = trimmedEnd < sourceText.length
          ? '${sourceText.substring(0, trimmedEnd)}...'
          : sourceText;
      return HighlightFieldResult(snippets: [leading]);
    }

    final matchSpans = <HighlightMatch>[];
    final wordAnalyzer = analyzer;
    for (final m in _wordPattern.allMatches(sourceText)) {
      final rawWord = m.group(0)!;
      final word = rawWord.toLowerCase();
      var isMatch = normalizedTerms.contains(word);
      if (!isMatch && wordAnalyzer != null) {
        final analyzed = wordAnalyzer.analyze(rawWord);
        isMatch = analyzed.any((t) => normalizedTerms.contains(t.term));
      }
      if (isMatch) {
        matchSpans.add(HighlightMatch(term: word, start: m.start, end: m.end));
      }
    }

    if (matchSpans.isEmpty) return const HighlightFieldResult();

    final snippets = <String>[];
    int lastSnippetEnd = -1;

    for (final firstMatch in matchSpans) {
      if (snippets.length >= maxSnippetsPerField) break;
      if (firstMatch.start < lastSnippetEnd) continue;

      final snippetStart = math.max(0, firstMatch.start - 30);
      final snippetEnd = math.min(
        sourceText.length,
        firstMatch.start + maxSnippetLength,
      );
      lastSnippetEnd = snippetEnd;

      final buffer = StringBuffer();
      if (snippetStart > 0) buffer.write('...');

      if (wrapMatches) {
        int cursor = snippetStart;
        for (final m in matchSpans) {
          if (m.end <= snippetStart) continue;
          if (m.start >= snippetEnd) break;

          final clampedStart = math.max(snippetStart, m.start);
          final clampedEnd = math.min(snippetEnd, m.end);
          if (clampedStart > cursor) {
            buffer.write(sourceText.substring(cursor, clampedStart));
          }
          buffer.write(preTag);
          buffer.write(sourceText.substring(clampedStart, clampedEnd));
          buffer.write(postTag);
          cursor = clampedEnd;
        }
        if (cursor < snippetEnd) {
          buffer.write(sourceText.substring(cursor, snippetEnd));
        }
      } else {
        buffer.write(sourceText.substring(snippetStart, snippetEnd));
      }

      if (snippetEnd < sourceText.length) buffer.write('...');
      snippets.add(buffer.toString());
    }

    return HighlightFieldResult(snippets: snippets, positions: matchSpans);
  }

  /// Highlights whole-word occurrences of [matchingTerms] in [sourceText]
  /// and returns contextual snippets.
  List<String> highlight(String sourceText, Set<String> matchingTerms) {
    if (sourceText.isEmpty || matchingTerms.isEmpty) return const [];
    return extract(sourceText, matchingTerms, wrapMatches: true).snippets;
  }
}
