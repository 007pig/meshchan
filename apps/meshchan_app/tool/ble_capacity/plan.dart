import 'dart:convert';
import 'dart:io';

import 'cases.dart';
import 'evidence.dart';

const _help = '''Meshchan 2C.4 BLE capacity checkpoint (offline)
  dry-run                              Print all codec-built fixture bytes and bounds
  prepare NEW_DIR tx|rx BUILD_JSON     Create one directional ordered plan and preflight templates
  prepare-observation NEW_DIR CASE BUILD_JSON
                                       Create one stock v1.19 host-only observation plan
  check DIR CASE                       Validate preflight and earlier case receipts
  stimulus DIR CASE                    Print the exact peer command for one approved inbound case
  verify DIR CASE                      Verify independent and host capture files
Use absolute paths. Hardware execution uses the separately built engineering app.
''';

Future<void> main(List<String> args) async {
  try {
    if (args.isEmpty ||
        args.length == 1 && ['--help', 'help', '-h'].contains(args.single)) {
      stdout.write(_help);
      return;
    }
    final Object? result;
    switch (args) {
      case ['dry-run']:
        result = await Future.wait(
          capacityCases.map(
            (fixture) => describeFixture(fixture, '0123456789'),
          ),
        );
      case ['prepare', final directory, final direction, final build]:
        await CapacityPlan.create(
          directory,
          direction,
          await readObject(build),
        );
        result = {'plan': '$directory/plan.json', 'radioAccess': false};
      case ['prepare-observation', final directory, final id, final build]:
        await CapacityPlan.createObservation(
          directory,
          id,
          await readObject(build),
        );
        result = {
          'plan': '$directory/plan.json',
          'qualificationEligible': false,
          'radioAccess': false,
        };
      case [final command, final directory, final id]
          when ['check', 'stimulus', 'verify'].contains(command):
        final plan = await CapacityPlan.read(directory);
        final fixture = plan.caseFor(id);
        if (command == 'verify') {
          result = await verifyCapacityCase(plan, fixture);
        } else {
          final preflight = await CapacityPreflight.read(plan, fixture);
          await requirePriorCases(plan, fixture, preflight);
          final facts = {
            ...plan.identity(fixture),
            'preflightSha256': preflight.digest,
            'radioAccess': false,
          };
          if (command == 'stimulus') {
            requireEvidence(
              fixture.inbound,
              'Outbound cases have no RF peer stimulus.',
            );
            result = {
              ...facts,
              'peerChannelIndex': preflight.peerChannelIndex,
              'routeDescriptor': 255,
              'dataType': capacityDataType,
              'payload': await describeBytes(fixture.payload(plan.runId)),
              'companionCommand': await describeBytes(
                fixture.peerCommand(plan.runId, preflight.peerChannelIndex!),
              ),
            };
          } else {
            result = facts;
          }
        }
      default:
        throw const FormatException(
          'Unknown command or arguments. Use --help.',
        );
    }
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(result));
  } on FormatException catch (error) {
    stderr.writeln('Capacity evidence rejected. ${error.message}');
    exitCode = 64;
  } on FileSystemException {
    stderr.writeln('Capacity evidence file could not be opened or created.');
    exitCode = 74;
  } catch (_) {
    stderr.writeln('Capacity evidence operation failed.');
    exitCode = 1;
  }
}
