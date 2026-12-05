import 'dart:typed_data';

import 'package:ardy_mini/ardy_mini.dart';
import 'package:test/test.dart';

// Expected values were printed by ARDY Mini's random.ts under Node 22.
void main() {
  test('PortableRandom matches the TypeScript generator', () {
    final r = PortableRandom(42);
    expect([r.nextUint32(), r.nextUint32(), r.nextUint32()], [2581720956, 1925393290, 3661312704]);
    final normals = Float32List(7);
    r.fillNormal(normals);
    expect(normals.toList(), [
      0.5150480270385742,
      -0.9867581725120544,
      0.2062276154756546,
      -1.75863778591156,
      0.32834991812705994,
      0.9619936943054199,
      -0.18235813081264496,
    ]);
  });

  test('string and negative seeds hash like the TypeScript', () {
    expect(seedToUint32('hello'), 1335831723);
    expect(seedToUint32(-5), 4294967291);
  });

  test('snapshot and restore continue the same sequence, also through JSON', () {
    final a = PortableRandom('body-1')..nextNormal();
    final snapshot = PortableRandomState.fromJson(a.snapshot().toJson());
    final expected = [a.nextNormal(), a.nextNormal(), a.nextUint32()];
    final b = PortableRandom('body-1')..restore(snapshot);
    expect([b.nextNormal(), b.nextNormal(), b.nextUint32()], expected);
    expect(() => PortableRandom(1).restore(snapshot), throwsArgumentError);
  });
}
