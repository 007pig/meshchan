import 'package:bluetooth_low_energy_darwin/src/api.dart';
import 'package:bluetooth_low_energy_darwin/src/api.g.dart';
import 'package:bluetooth_low_energy_darwin/src/central_manager_impl.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('GATT discovery requests descriptors for each characteristic', () async {
    const peripheralUuid = '00000000-0000-0000-0000-000000000001';
    const serviceHandle = 10;
    const firstCharacteristic = 20;
    const secondCharacteristic = 21;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    void mock(String method, Object? Function(Object?) reply) {
      final channel = BasicMessageChannel<Object?>(
        'dev.flutter.pigeon.bluetooth_low_energy_darwin.CentralManagerHostApi.$method',
        CentralManagerHostApi.pigeonChannelCodec,
      );
      messenger.setMockDecodedMessageHandler(channel, (message) async {
        return reply(message);
      });
      addTearDown(() => messenger.setMockDecodedMessageHandler(channel, null));
    }

    mock('initialize', (_) => [null]);
    mock('getState', (_) => [BluetoothLowEnergyStateArgs.poweredOn]);
    mock(
      'discoverServices',
      (_) => [
        [
          GATTServiceArgs(
            hashCodeArgs: serviceHandle,
            uuidArgs: '180F',
            isPrimaryArgs: true,
            includedServicesArgs: [],
            characteristicsArgs: [],
          ),
        ],
      ],
    );
    mock('discoverIncludedServices', (_) => [[]]);
    mock('discoverCharacteristics', (message) {
      expect(message, [peripheralUuid, serviceHandle]);
      return [
        [
          for (final (handle, uuid) in [
            (firstCharacteristic, '2A19'),
            (secondCharacteristic, '2A1A'),
          ])
            GATTCharacteristicArgs(
              hashCodeArgs: handle,
              uuidArgs: uuid,
              propertyNumbersArgs: [],
              descriptorsArgs: [],
            ),
        ],
      ];
    });
    final descriptorRequests = <int>[];
    mock('discoverDescriptors', (message) {
      final [uuid, rawHandle] = message as List<Object?>;
      final handle = rawHandle as int;
      expect(uuid, peripheralUuid);
      descriptorRequests.add(handle);
      return switch (handle) {
        firstCharacteristic => [
          [GATTDescriptorArgs(hashCodeArgs: 31, uuidArgs: '2901')],
        ],
        secondCharacteristic => [
          [GATTDescriptorArgs(hashCodeArgs: 32, uuidArgs: '2902')],
        ],
        _ => ['illegalArgument', null, null],
      };
    });

    final manager = CentralManagerImpl();
    addTearDown(() => CentralManagerFlutterApi.setUp(null));
    await manager.stateChanged.first;
    final services = await manager.discoverGATT(
      PeripheralArgs(uuidArgs: peripheralUuid).toPeripheral(),
    );

    expect(descriptorRequests, [firstCharacteristic, secondCharacteristic]);
    expect(
      services.single.characteristics.map(
        (characteristic) => characteristic.descriptors.single.hashCode,
      ),
      [31, 32],
    );
  });
}
