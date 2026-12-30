import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:chatter/web_direct_file_transfer.dart';

void main() {
  test('streams files larger than 25 MB in bounded transport chunks', () async {
    const sourceSize = 26 * 1024 * 1024;
    Stream<List<int>> source() async* {
      var remaining = sourceSize;
      while (remaining > 0) {
        final length = remaining.clamp(0, 64 * 1024).toInt();
        yield Uint8List(length);
        remaining -= length;
      }
    }

    var received = 0;
    var chunks = 0;
    await for (final chunk in WebDirectFileTransfer.chunkForTransport(source())) {
      expect(chunk.length, lessThanOrEqualTo(16 * 1024));
      expect(chunk, isNotEmpty);
      received += chunk.length;
      chunks++;
    }

    expect(received, sourceSize);
    expect(chunks, greaterThan(1600));
  });

  test('rejects an invalid transport chunk size', () {
    expect(
      () => WebDirectFileTransfer.chunkForTransport(const Stream.empty(), chunkBytes: 0),
      throwsArgumentError,
    );
  });
}
