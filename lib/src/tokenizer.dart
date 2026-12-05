// SPDX-License-Identifier: Apache-2.0
//
// A BERT WordPiece tokenizer for all-MiniLM-L6-v2, read from its
// tokenizer.json. It follows the pipeline that file declares (BertNormalizer
// with lowercase and accent stripping, BertPreTokenizer, WordPiece, the
// [CLS] A [SEP] template), like the Hugging Face tokenizer ARDY Mini uses, and
// ARDY Mini's truncation (web/src/runtime/tokenizer.ts: keep the final [SEP]).

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'unicode_tables.dart';

/// Token ids, attention mask and token type ids of one prompt.
final class ArdyEncodedPrompt {
  ArdyEncodedPrompt(this.inputIds, this.attentionMask, this.tokenTypeIds);
  final Int64List inputIds;
  final Int64List attentionMask;
  final Int64List tokenTypeIds;
  int get length => inputIds.length;
}

bool _inRanges(List<int> ranges, int cp) {
  var low = 0;
  var high = ranges.length ~/ 2 - 1;
  while (low <= high) {
    final mid = (low + high) >> 1;
    if (cp < ranges[mid * 2]) {
      high = mid - 1;
    } else if (cp > ranges[mid * 2 + 1]) {
      low = mid + 1;
    } else {
      return true;
    }
  }
  return false;
}

bool _isWhitespace(int cp) =>
    cp == 0x20 || cp == 0x09 || cp == 0x0A || cp == 0x0D || _inRanges(spaceSeparatorRanges, cp);

bool _isControl(int cp) {
  if (cp == 0x09 || cp == 0x0A || cp == 0x0D) return false;
  return _inRanges(controlRanges, cp);
}

bool _isPunctuation(int cp) =>
    (cp >= 33 && cp <= 47) ||
    (cp >= 58 && cp <= 64) ||
    (cp >= 91 && cp <= 96) ||
    (cp >= 123 && cp <= 126) ||
    _inRanges(punctuationRanges, cp);

// The CJK blocks BERT pads with spaces (handle_chinese_chars).
bool _isChineseChar(int cp) =>
    (cp >= 0x4E00 && cp <= 0x9FFF) ||
    (cp >= 0x3400 && cp <= 0x4DBF) ||
    (cp >= 0x20000 && cp <= 0x2A6DF) ||
    (cp >= 0x2A700 && cp <= 0x2B73F) ||
    (cp >= 0x2B740 && cp <= 0x2B81F) ||
    (cp >= 0x2B820 && cp <= 0x2CEAF) ||
    (cp >= 0xF900 && cp <= 0xFAFF) ||
    (cp >= 0x2F800 && cp <= 0x2FA1F);

/// The text encoder's tokenizer.
final class ArdyTokenizer {
  ArdyTokenizer._(this._vocab, this._maxLength, this._unk, this._cls, this._sep, this._prefix, this._maxCharsPerWord);

  /// Reads a `tokenizer.json` file.
  factory ArdyTokenizer.fromFile(String tokenizerJsonPath, {required int maxLength}) => ArdyTokenizer.fromJson(
    jsonDecode(File(tokenizerJsonPath).readAsStringSync()) as Map<String, dynamic>,
    maxLength: maxLength,
  );

  /// Builds the tokenizer from a decoded `tokenizer.json`. Only the BERT
  /// WordPiece pipeline of all-MiniLM-L6-v2 is supported.
  factory ArdyTokenizer.fromJson(Map<String, dynamic> json, {required int maxLength}) {
    if (maxLength < 1) throw RangeError.value(maxLength, 'maxLength');
    final model = json['model'] as Map<String, dynamic>;
    if (model['type'] != 'WordPiece') {
      throw FormatException('expected a WordPiece model, got ${model['type']}');
    }
    final normalizer = json['normalizer'] as Map<String, dynamic>;
    if (normalizer['type'] != 'BertNormalizer' ||
        normalizer['lowercase'] != true ||
        normalizer['clean_text'] != true ||
        normalizer['handle_chinese_chars'] != true ||
        normalizer['strip_accents'] != null) {
      throw FormatException('unsupported normalizer ${jsonEncode(normalizer)}');
    }
    if ((json['pre_tokenizer'] as Map)['type'] != 'BertPreTokenizer') {
      throw const FormatException('expected BertPreTokenizer');
    }
    final vocab = (model['vocab'] as Map<String, dynamic>).map((k, v) => MapEntry(k, v as int));
    return ArdyTokenizer._(
      vocab,
      maxLength,
      vocab[model['unk_token'] as String]!,
      vocab['[CLS]']!,
      vocab['[SEP]']!,
      model['continuing_subword_prefix'] as String,
      model['max_input_chars_per_word'] as int,
    );
  }

  final Map<String, int> _vocab;
  final int _maxLength;
  final int _unk;
  final int _cls;
  final int _sep;
  final String _prefix;
  final int _maxCharsPerWord;

  String _normalize(String text) {
    final cleaned = StringBuffer();
    for (final cp in text.runes) {
      if (cp == 0 || cp == 0xFFFD || _isControl(cp)) continue;
      if (_isWhitespace(cp)) {
        cleaned.write(' ');
      } else if (_isChineseChar(cp)) {
        cleaned
          ..write(' ')
          ..writeCharCode(cp)
          ..write(' ');
      } else {
        cleaned.writeCharCode(cp);
      }
    }
    // strip_accents is null, so it follows lowercase (true): NFD, drop Mn.
    final decomposed = unorm.nfd(cleaned.toString());
    final stripped = StringBuffer();
    for (final cp in decomposed.runes) {
      if (!_inRanges(nonspacingMarkRanges, cp)) stripped.writeCharCode(cp);
    }
    return stripped.toString().toLowerCase();
  }

  List<String> _preTokenize(String text) {
    final words = <String>[];
    final current = StringBuffer();
    void flush() {
      if (current.isNotEmpty) {
        words.add(current.toString());
        current.clear();
      }
    }

    for (final cp in text.runes) {
      if (_isWhitespace(cp)) {
        flush();
      } else if (_isPunctuation(cp)) {
        flush();
        words.add(String.fromCharCode(cp));
      } else {
        current.writeCharCode(cp);
      }
    }
    flush();
    return words;
  }

  void _wordPiece(String word, List<int> out) {
    final chars = word.runes.toList();
    if (chars.length > _maxCharsPerWord) {
      out.add(_unk);
      return;
    }
    final pieces = <int>[];
    var start = 0;
    while (start < chars.length) {
      var end = chars.length;
      int? found;
      while (start < end) {
        var piece = String.fromCharCodes(chars.sublist(start, end));
        if (start > 0) piece = '$_prefix$piece';
        final id = _vocab[piece];
        if (id != null) {
          found = id;
          break;
        }
        end -= 1;
      }
      if (found == null) {
        out.add(_unk);
        return;
      }
      pieces.add(found);
      start = end;
    }
    out.addAll(pieces);
  }

  /// Encodes [prompt] as `[CLS] tokens [SEP]`, truncated to the maximum
  /// length while keeping the final `[SEP]`.
  ArdyEncodedPrompt encode(String prompt) {
    final ids = <int>[_cls];
    for (final word in _preTokenize(_normalize(prompt))) {
      _wordPiece(word, ids);
    }
    ids.add(_sep);
    final kept = ids.length <= _maxLength
        ? ids
        : _maxLength == 1
        ? [ids.last]
        : [...ids.sublist(0, _maxLength - 1), ids.last];
    return ArdyEncodedPrompt(
      Int64List.fromList(kept),
      Int64List.fromList(List.filled(kept.length, 1)),
      Int64List(kept.length),
    );
  }
}
