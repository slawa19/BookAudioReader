import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:audiobook_reader/book/parse.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/book_samples.dart';

Matcher _failure(ParseFailure reason, [String? detail]) {
  final failure = isA<BookParseException>().having((e) => e.reason, 'reason', reason);
  return throwsA(detail == null ? failure : failure.having((e) => e.technical, 'technical', contains(detail)));
}

// A single deflated entry with a data descriptor. Only the central directory
// needs editing to exercise missing and incorrect size claims.
Uint8List _streamed(int size) {
  final archive = Archive()..addFile(ArchiveFile('book.fb2', size, Uint8List(size)));
  return ZipEncoder(streamed: true).encodeBytes(archive);
}

int _centralOffset(ByteData data) => data.getUint32(data.lengthInBytes - 6, Endian.little);

void main() {
  test('an EPUB just below the total limit can be detected and read', () {
    final padding = Uint8List(maxZipEntryBytes - 128 * 1024);
    final book = epub(raw: {for (var i = 0; i < 4; i++) 'padding$i': padding});
    expect(detectFormat(book), SourceFormat.epub);
    expect(parseBook(book).format, SourceFormat.epub);
  });

  test('one oversized entry is refused before extraction and during streaming', () {
    final bytes = _streamed(maxZipEntryBytes + 1);
    expect(() => parseBook(bytes), _failure(ParseFailure.unsupported, 'ZIP entry exceeds'));
    final data = ByteData.sublistView(bytes);
    data.setUint32(_centralOffset(data) + 24, 0, Endian.little);
    expect(() => parseBook(bytes), _failure(ParseFailure.unsupported, 'ZIP archive exceeds size limit'));
  });

  test('entries at the individual limit still count toward the aggregate limit', () {
    // Duplicate names must consume the full budget even though only one value survives in the map.
    final padding = Uint8List(maxZipEntryBytes);
    final output = OutputMemoryStream();
    final encoder = ZipEncoder(streamed: true)..startEncode(output);
    for (var i = 0; i < 4; i++) {
      encoder.add(ArchiveFile('padding', padding.length, padding));
    }
    encoder
      ..add(ArchiveFile('book.fb2', 16, Uint8List(16)))
      ..endEncode();
    final bytes = output.getBytes();
    expect(() => parseBook(bytes), _failure(ParseFailure.unsupported, 'ZIP archive exceeds $maxZipTotalBytes'));

    // Leave the final entry's size only in its data descriptor. There is no budget left for its first byte.
    final data = ByteData.sublistView(bytes);
    var last = _centralOffset(data);
    for (var i = 0; i < 4; i++) {
      // Fixed header followed by the name, extra field and comment.
      last +=
          46 +
          data.getUint16(last + 28, Endian.little) +
          data.getUint16(last + 30, Endian.little) +
          data.getUint16(last + 32, Endian.little);
    }
    expect(data.getUint32(last, Endian.little), ZipFileHeader.signature);
    data.setUint32(last + 24, 0, Endian.little);
    expect(() => parseBook(bytes), _failure(ParseFailure.unsupported, 'ZIP archive exceeds size limit'));
  });

  test('the entry count includes directories', () {
    final files = {
      for (var i = 1; i < maxZipEntries; i++) 'folder$i/': <int>[],
      'book.fb2': [1],
    };
    expect(detectFormat(zip(files)), SourceFormat.fb2Zip);
    files['extra/'] = [];
    expect(() => detectFormat(zip(files)), _failure(ParseFailure.unsupported, 'Too many ZIP entries'));
  });

  test('truncation, CRC errors, understated sizes and corrupt deflate are unreadable', () {
    final bytes = _streamed(4096);
    final data = ByteData.sublistView(bytes);
    final central = _centralOffset(data);
    final payload = 30 + data.getUint16(26, Endian.little) + data.getUint16(28, Endian.little);
    expect(data.getUint16(8, Endian.little), 8);
    final badCrc = Uint8List.fromList(bytes)..[central + 16] ^= 1;
    final wrongSize = Uint8List.fromList(bytes);
    ByteData.sublistView(wrongSize).setUint32(central + 24, 1, Endian.little);
    final badDeflate = Uint8List.fromList(bytes)..[payload] |= 6; // Reserved deflate block type.
    for (final broken in [
      bytes.sublist(0, 10),
      bytes.sublist(0, bytes.length - 1),
      badCrc,
      wrongSize,
      badDeflate,
    ]) {
      expect(() => detectFormat(broken), _failure(ParseFailure.unreadable));
      expect(() => parseBook(broken), _failure(ParseFailure.unreadable));
    }
  });
}
