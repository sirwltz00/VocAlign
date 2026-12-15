import 'package:flutter_test/flutter_test.dart';
import 'package:vocalign/lyrics_to_lab.dart';

void main() {
  group('JapaneseG2p.romajiToHiragana', () {
    test('converts common Hepburn lyrics', () {
      expect(
        JapaneseG2p.romajiToHiragana('kimi no koto ga suki'),
        'きみのことがすき',
      );
    });

    test('handles syllabic n and gemination', () {
      expect(JapaneseG2p.romajiToHiragana('konnichiwa'), 'こんにちわ');
      expect(JapaneseG2p.romajiToHiragana('gakkou'), 'がっこう');
    });

    test('handles long-vowel macrons', () {
      expect(JapaneseG2p.romajiToHiragana('Tōkyō'), 'とうきょう');
    });
  });

  group('JapaneseG2p.kanaToModelTokens', () {
    const arpabetVocab = <String, int>{
      'SP': 0,
      'K': 1,
      'IY1': 2,
      'M': 3,
      'N': 4,
      'OW1': 5,
      'T': 6,
      'AA1': 7,
      'G': 8,
      'S': 9,
      'UW1': 10,
    };

    test('decomposes kana into tokens found in the model vocabulary', () {
      expect(
        JapaneseG2p.kanaToModelTokens('きみのことがすき', arpabetVocab),
        ['K', 'IY1', 'M', 'IY1', 'N', 'OW1', 'K', 'OW1', 'T', 'OW1', 'G', 'AA1', 'S', 'UW1', 'K', 'IY1'],
      );
    });

    test('recognizes stress-marked ARPABET vowels at all stress levels', () {
      const stressVocab = <String, int>{
        'SP': 0,
        'K': 1,
        'AA0': 2,
        'AA1': 3,
        'AA2': 4,
        'IY2': 5,
        'UW2': 6,
        'EH2': 7,
        'OW2': 8,
      };
      expect(JapaneseG2p.kanaToModelTokens('か', stressVocab), ['K', 'AA0']);
      expect(JapaneseG2p.kanaToModelTokens('き', stressVocab), ['K', 'IY2']);
      expect(JapaneseG2p.kanaToModelTokens('く', stressVocab), ['K', 'UW2']);
      expect(JapaneseG2p.kanaToModelTokens('け', stressVocab), ['K', 'EH2']);
      expect(JapaneseG2p.kanaToModelTokens('こ', stressVocab), ['K', 'OW2']);
    });

    test('repeats the preceding vowel for おう / えい long-vowel spelling', () {
      expect(
        JapaneseG2p.kanaToModelTokens('こう', arpabetVocab),
        ['K', 'OW1', 'OW1'],
      );
    });

    test('uses a doubled consonant for small tsu when there is no closure token', () {
      expect(
        JapaneseG2p.kanaToModelTokens('っか', arpabetVocab),
        ['K', 'K', 'AA1'],
      );
    });

    test('fails clearly when the selected model cannot represent a phone', () {
      expect(
        () => JapaneseG2p.kanaToModelTokens('ぱ', arpabetVocab),
        throwsA(isA<FormatException>()),
      );
    });
  });
}
