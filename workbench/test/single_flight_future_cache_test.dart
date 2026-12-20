import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:chatter/single_flight_future_cache.dart';

void main() {
  group('SingleFlightFutureCache', () {
    test('concurrent callers share one in-flight initialization', () async {
      final cache = SingleFlightFutureCache<String, int>();
      final gate = Completer<int>();
      var loads = 0;

      final first = cache.get('account-a', () {
        loads++;
        return gate.future;
      });
      final second = cache.get('account-a', () {
        loads++;
        return Future<int>.value(99);
      });

      expect(loads, 1);
      gate.complete(7);
      expect(await Future.wait([first, second]), [7, 7]);
      expect(loads, 1);
    });

    test('failed initialization is evicted and can be retried', () async {
      final cache = SingleFlightFutureCache<String, int>();
      var loads = 0;

      await expectLater(
        cache.get('account-a', () {
          loads++;
          throw StateError('first attempt failed');
        }),
        throwsA(isA<StateError>()),
      );

      expect(await cache.get('account-a', () {
        loads++;
        return Future<int>.value(8);
      }), 8);
      expect(loads, 2);
    });

    test('different account keys initialize independently', () async {
      final cache = SingleFlightFutureCache<String, int>();
      final values = await Future.wait([
        cache.get('account-a', () async => 1),
        cache.get('account-b', () async => 2),
      ]);
      expect(values, [1, 2]);
    });
  });
}
