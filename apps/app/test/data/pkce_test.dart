import 'package:flutter_test/flutter_test.dart';
import 'package:shelf/platform/network/sha256.dart';

void main() {
  test('matches RFC 7636 Appendix B S256 PKCE test vector', () {
    const verifier = 'dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk';
    expect(
      computePkceS256Challenge(verifier),
      'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM',
    );
  });

  test('sha256Hex matches standard NIST vector and generates valid verifiers', () {
    expect(
      sha256Hex('abc'),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
    final v = generatePkceVerifier(64);
    expect(v.length, 64);
    expect(RegExp(r'^[A-Za-z0-9\-._~]+$').hasMatch(v), isTrue);
  });
}
