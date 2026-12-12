import 'package:meshchan_core/meshchan_core.dart';
import 'package:test/test.dart';

void main() {
  final id = LocalId('abcdef0123456789' * 2);
  final other = LocalId('b' * 32);
  const name = '  山顶📻 Marker  ';
  const path = ' /absent/Marker USB ';
  const host = 'Marker.Example.invalid.';
  const hint = '蓝色 Marker 🎒';
  const port = 54321;
  final usb = UsbConnectionContent(name: name, portPath: path);
  final tcp = TcpConnectionContent(name: name, host: host, port: port);
  final ble = BleConnectionContent(name: name, hint: hint);

  test('offline construction preserves exact fields without discovery', () {
    expect(usb.name, name);
    expect(usb.portPath, path);
    expect(tcp.host, host);
    expect(tcp.port, port);
    expect(ble.hint, hint);
    expect(BleConnectionContent(name: name).hint, isNull);
    for (final value in ['192.0.2.1', '2001:db8::1']) {
      for (final boundary in [1, 65535]) {
        final content = TcpConnectionContent(
          name: name,
          host: value,
          port: boundary,
        );
        expect(content.host, value);
        expect(content.port, boundary);
      }
    }
  });

  test('invalid fields expose only the safe Core error', () {
    const broken = 'Marker\ud800';
    for (final build in <Object Function()>[
      () => LocalId('Marker'),
      () => BleConnectionContent(name: ' \t\n'),
      () => UsbConnectionContent(name: broken, portPath: path),
      () => BleConnectionContent(name: name, hint: broken),
      for (final value in [' ', 'Marker\x00', broken])
        () => UsbConnectionContent(name: name, portPath: value),
      for (final value in [
        '[::1]',
        'fe80::1%Marker',
        'bad Marker',
        '256.0.0.1',
        broken,
      ])
        () => TcpConnectionContent(name: name, host: value, port: port),
      for (final value in [0, 65536])
        () => TcpConnectionContent(name: name, host: host, port: value),
    ]) {
      expect(
        build,
        throwsA(
          isA<CoreException>()
              .having((e) => e.code, 'code', CoreErrorCode.invalidInput)
              .having(
                (e) => e.toString(),
                'message',
                'CoreException(invalid_input)',
              ),
        ),
      );
    }
  });

  test('default strings omit private fields', () {
    for (final content in [usb, tcp, ble]) {
      final record = SavedConnection(id: id, content: content);
      final output = [id, content, record, LastUsedConnection(id)].join();
      for (final marker in [
        id.value,
        name,
        path,
        host,
        '$port',
        hint,
        'Marker',
      ]) {
        expect(output, isNot(contains(marker)));
      }
    }
  });

  test(
    'replacement and rename preserve identity without retaining old fields',
    () {
      final original = SavedConnection(id: id, content: usb);
      final renamed = original.replace(
        UsbConnectionContent(name: 'New', portPath: path),
      );
      expect(renamed.content.name, 'New');
      expect(original.content.name, name);
      final pointer = LastUsedConnection(id);
      for (final edited in [
        renamed,
        renamed.replace(tcp),
        renamed.replace(tcp).replace(ble),
      ]) {
        expect(edited.id, id);
        expect(pointer.candidate([edited]), same(edited));
      }
      expect(renamed.replace(tcp).content, same(tcp));
      expect(renamed.replace(tcp).replace(ble).content, same(ble));
    },
  );

  test('only an explicitly confirmed saved source proposes a new ID', () {
    for (final content in [usb, tcp, ble]) {
      final first = SavedConnection(id: other, content: content);
      final second = SavedConnection(id: id, content: content);
      final records = [first, second];
      expect(const LastUsedConnection().candidate(records), isNull);
      final prior = LastUsedConnection(other);
      expect(prior.candidate([second]), isNull);
      expect(prior.afterConfirmedUse(savedSource: null), same(prior));
      final proposed = prior.afterConfirmedUse(savedSource: second);
      expect(prior.candidate(records), same(first));
      expect(proposed.candidate(records), same(second));
      expect(proposed.afterDelete(other), same(proposed));
      expect(proposed.afterDelete(LocalId(id.value)).id, isNull);
    }
  });
}
