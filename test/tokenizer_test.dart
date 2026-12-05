import 'package:ardy_mini/ardy_mini.dart';
import 'package:test/test.dart';

// A tiny vocabulary with the same pipeline as all-MiniLM-L6-v2's
// tokenizer.json. The full vocabulary is checked against the Hugging Face
// tokenizer in golden_test.dart.
Map<String, dynamic> _tokenizerJson() {
  const words = ['[PAD]', '[UNK]', '[CLS]', '[SEP]', 'a', 'person', 'wave', '##s', 'cafe', '!', ',', '人', 'jump'];
  return {
    'normalizer': {
      'type': 'BertNormalizer',
      'clean_text': true,
      'handle_chinese_chars': true,
      'strip_accents': null,
      'lowercase': true,
    },
    'pre_tokenizer': {'type': 'BertPreTokenizer'},
    'model': {
      'type': 'WordPiece',
      'unk_token': '[UNK]',
      'continuing_subword_prefix': '##',
      'max_input_chars_per_word': 10,
      'vocab': {for (var i = 0; i < words.length; i++) words[i]: i},
    },
  };
}

void main() {
  final tokenizer = ArdyTokenizer.fromJson(_tokenizerJson(), maxLength: 8);

  test('normalizes, splits punctuation and word pieces', () {
    expect(tokenizer.encode('  A PERSON waves!').inputIds, [2, 4, 5, 6, 7, 9, 3]);
  });

  test('strips accents, pads CJK, unknown words and over-long words', () {
    expect(tokenizer.encode('Café人xyz').inputIds, [2, 8, 11, 1, 3]);
    expect(tokenizer.encode('jumpjumpjump').inputIds, [2, 1, 3]);
  });

  test('truncates but keeps the final [SEP]', () {
    final encoded = tokenizer.encode('a a a a a a a a a a');
    expect(encoded.inputIds, [2, 4, 4, 4, 4, 4, 4, 3]);
    expect(encoded.attentionMask, everyElement(1));
    expect(encoded.tokenTypeIds, everyElement(0));
  });

  test('rejects a tokenizer it does not implement', () {
    final json = _tokenizerJson();
    (json['model'] as Map)['type'] = 'BPE';
    expect(() => ArdyTokenizer.fromJson(json, maxLength: 8), throwsFormatException);
  });
}
