import 'package:convert_the_spire_reborn/src/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only a later version is an update', () {
    expect(UpdateService.isNewer('16.5.0', '16.4.6'), isTrue);
    expect(UpdateService.isNewer('16.4.6', '16.4.6'), isFalse);
    expect(UpdateService.isNewer('16.4.5', '16.4.6'), isFalse);
    expect(UpdateService.isNewer('16.10.0', '16.9.9'), isTrue);
  });

  test('the GitHub build on Android has the version it says', () {
    expect(UpdateService.isNewer('16.4.6', '16.4.6-github'), isFalse);
    expect(UpdateService.isNewer('16.4.7', '16.4.6-github'), isTrue);
    expect(UpdateService.isNewer('16.4.6', '16.4.6+1316'), isFalse);
  });
}
