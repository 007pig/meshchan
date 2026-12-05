import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/ble_recorded_gui.dart';

void main() {
  late Directory home;
  late Directory fixture;
  late String product, executable;

  setUp(() {
    final temporary = Directory.systemTemp.createTempSync('ble-recorded-gui-');
    addTearDown(() => temporary.deleteSync(recursive: true));
    home = Directory(temporary.resolveSymbolicLinksSync());
    product = '${home.path}/utm-ui-isolation/products/diagnostic-DebugDevice';
    executable = '$product/Meshchan.app/Contents/MacOS/Meshchan';
    fixture = Directory('$product/fixture')..createSync(recursive: true);
  });

  String resolve(String path) => resolveRecordedGuiFixture(
    ['--data-dir=$path'],
    executable: executable,
    home: home.path,
  );

  test('accepts the real fixture beside the launched product', () {
    expect(resolve(fixture.path), fixture.path);
  });

  test('rejects a fixture symlink before opening its target', () {
    final unrelated = Directory('${home.path}/other-data')..createSync();
    final database = File('${unrelated.path}/meshchan.sqlite')
      ..writeAsStringSync('owned sentinel');
    fixture.deleteSync();
    Link(fixture.path).createSync(unrelated.path);

    expect(() => resolve(fixture.path), throwsFormatException);
    expect(database.readAsStringSync(), 'owned sentinel');
    expect(unrelated.listSync().map((entry) => entry.path), [database.path]);
  });

  test('rejects a sibling product and a symlink in the product path', () {
    final sibling = Directory('$product-sibling/fixture')
      ..createSync(recursive: true);
    expect(() => resolve(sibling.path), throwsFormatException);

    fixture.deleteSync();
    Directory(product).deleteSync();
    Link(product).createSync(sibling.parent.path);
    expect(() => resolve(fixture.path), throwsFormatException);
  });

  test('rejects a missing fixture and a launch outside the guest home', () {
    expect(
      () => resolveRecordedGuiFixture(
        ['--data-dir=${fixture.path}'],
        executable: executable,
        home: '${home.path}/different-home',
      ),
      throwsFormatException,
    );
    fixture.deleteSync();
    expect(() => resolve(fixture.path), throwsFormatException);
  });
}
