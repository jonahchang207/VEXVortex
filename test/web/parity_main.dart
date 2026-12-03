// Entry point for the VM ↔ web parity check (test/web/parity_check.mjs):
// prints the shared fixture's results for the baseline net, a fixed probe
// net and MatchNet.active(). Run on the Dart VM (`dart run`) and as dart2js
// JavaScript (`dart compile js`, the compiler behind `flutter build web`).
import 'parity_fixture.dart';

void main() {
  // ignore: avoid_print
  print(parityDump());
}
