#!/usr/bin/env python3
"""Phase 2B.5 product TCP deployment acceptance.

`prepare`, `validate`, `retest`, `ingest` and `summarize` are offline. They
open no sockets, resolve no names, read no secrets and start no product
processes. `resolve` is the explicit network preflight for a DNS target.
`execute` runs exactly one planned CLI case, or the counterpart of one App
case, after it checks the plan, the operator's authorization file, the
product bytes and the evidence gates.

This format is independent of the 1B.9 H0-H7 matrix, the CLI schemaVersion
and the SQLite schema.
"""
import argparse
from contextlib import contextmanager
import datetime
import fcntl
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import secrets
import shlex
import shutil
import signal
import socket
import subprocess
import sys
import time
import unicodedata

INPUT_FORMAT = 'meshchan-tcp-deployment-input'
PLAN_FORMAT = 'meshchan-tcp-deployment-plan'
AUTHORIZATION_FORMAT = 'meshchan-tcp-deployment-authorization'
RECEIPT_FORMAT = 'meshchan-tcp-deployment-receipt'
SUMMARY_FORMAT = 'meshchan-tcp-deployment-summary'
FORMAT_VERSION = 1
ROOT = Path(__file__).resolve().parents[1]
DART = '/opt/homebrew/share/flutter/bin/cache/dart-sdk/bin/dart'
PEER = ROOT / 'apps/meshctl/tool/openhop_peer.dart'
PEER_SOURCES = ('apps/meshctl/tool', 'apps/meshctl/lib', 'packages/meshcore_link/lib')

LEDGER_STATUSES = ('SOURCE_REVIEWED', 'HISTORICAL_OBSERVATION', 'CURRENT_METADATA_VERIFIED',
                   'CURRENT_BEHAVIOR_VERIFIED', 'PENDING_VERIFICATION', 'UNKNOWN')
VERDICTS = ('PASS', 'FAIL', 'BLOCKED', 'UNVERIFIED', 'UNCONFIRMED', 'NOT_RUN')
# A remote-quiescence or attribution claim must come from the server side or
# an enforced boundary. These local or indirect facts never establish it.
INDEPENDENT_SOURCES = {'server-instrumentation', 'server-log', 'admission-boundary',
                       'controlled-capture', 'operator-controlled-observation'}
NON_EVIDENCE_SOURCES = {'local-eof', 'local-close', 'gate-free', 'quiet-wait', 'buffer-drain',
                        'new-socket', 'target-equality', 'rest-running', 'process-exit',
                        'product', 'product-session', 'metadata'}
METADATA_METHODS = {'management-read-only', 'configuration-file', 'installed-artifact'}
FAULT_BOUNDARIES = {'tcp-disconnect', 'modem-loss'}
HOOK_BANNER = re.compile(r'(?m)^(?:Running build hooks\.\.\.[ \t]*)+')
MAX_INPUT_BYTES = 1 << 20
CANCEL_SETTLE_SECONDS = 5

# Raw send capacity follows companion_messages.dart; diagnostic content
# subtracts the 34-byte header from ping_pong.dart.
SERIAL_CONTENT_LIMIT, SEND_PREFIX, RADIO_PAYLOAD_LIMIT, DIAGNOSTIC_HEADER = 176, 5, 165, 34


class AcceptanceError(ValueError):
    pass


def utc():
    return datetime.datetime.now(datetime.timezone.utc).isoformat().replace('+00:00', 'Z')


def parse_utc(value, name):
    if not isinstance(value, str):
        raise AcceptanceError(f'{name} must be a UTC timestamp.')
    try:
        parsed = datetime.datetime.fromisoformat(value.replace('Z', '+00:00'))
    except ValueError as error:
        raise AcceptanceError(f'{name} must be a UTC timestamp.') from error
    if parsed.tzinfo is None or parsed.utcoffset() != datetime.timedelta(0):
        raise AcceptanceError(f'{name} must be in UTC.')
    return parsed


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def canonical(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':')).encode()


def read_json(path, limit=MAX_INPUT_BYTES):
    data = Path(path).read_bytes()
    if len(data) > limit:
        raise AcceptanceError(f'{path} exceeds its input limit.')
    return json.loads(data), data


def _private_directory(value, name):
    path = Path(value)
    if not path.is_absolute():
        raise AcceptanceError(f'{name} must be an absolute private directory outside the checkout.')
    path = path.resolve()
    if path.is_relative_to(ROOT):
        raise AcceptanceError(f'{name} must be outside the checkout.')
    return path


def _planned_evidence_root(plan):
    planned = plan['context']['evidenceRoot']
    if not isinstance(planned, str):
        raise AcceptanceError('The plan needs an evidence directory.')
    canonical_root = _private_directory(planned, 'Planned evidence')
    if planned != str(canonical_root):
        raise AcceptanceError('The plan stores a non-canonical evidence directory. Prepare a new plan with the '
                              'canonical path to the same directory and obtain new authorization.')
    return canonical_root


def _evidence_root(plan, evidence):
    root = _private_directory(evidence, 'Evidence')
    if root != _planned_evidence_root(plan):
        raise AcceptanceError('Evidence directory differs from the one bound to this plan.')
    return root


# Target, route and option rules -------------------------------------------------

_LABEL = re.compile(r'[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?')
_DOCUMENTATION_NETWORKS = [ipaddress.ip_network(n) for n in
                           ('192.0.2.0/24', '198.51.100.0/24', '203.0.113.0/24', '2001:db8::/32')]


def ip_literal(host):
    try:
        if ':' in host:
            if '%' in host or '[' in host:
                return None
            return ipaddress.IPv6Address(host)
        return ipaddress.IPv4Address(host)
    except ValueError:
        return None


def valid_tcp_host(host):
    """Mirror the static TcpTarget host rules without resolving anything."""
    if not isinstance(host, str) or not host or not host.isascii() or any(c.isspace() for c in host):
        return False
    if ip_literal(host) is not None:
        return True
    if ':' in host:
        return False
    name = host[:-1] if host.endswith('.') else host
    if not name or len(name) > 253:
        return False
    labels = name.split('.')
    if any(len(label) > 63 or not _LABEL.fullmatch(label) for label in labels):
        return False
    return not (len(labels) > 1 and all(label.isdigit() for label in labels))


def placeholder_target(host):
    """Documentation, loopback and example names are never a deployment."""
    address = ip_literal(host)
    if address is not None:
        return address.is_loopback or any(address in n for n in _DOCUMENTATION_NETWORKS)
    name = host.rstrip('.').lower()
    return name == 'localhost' or any(name == s or name.endswith('.' + s)
                                      for s in ('example', 'invalid', 'test', 'localhost'))


def parse_uint8(text):
    if not isinstance(text, str):
        raise AcceptanceError('Protocol integers are strings in decimal or 0x hexadecimal.')
    if re.fullmatch(r'[0-9]+', text):
        value = int(text, 10)
    elif re.fullmatch(r'0[xX][0-9a-fA-F]+', text):
        value = int(text[2:], 16)
    else:
        raise AcceptanceError('Protocol integer must use decimal or 0x hexadecimal syntax.')
    if not 0 <= value <= 255:
        raise AcceptanceError('Protocol integer must fit uint8.')
    return value


def raw_capacity(descriptor, path_hex):
    value = parse_uint8(descriptor)
    if not isinstance(path_hex, str) or not re.fullmatch(r'(?:[0-9a-fA-F]{2})*', path_hex):
        raise AcceptanceError('Route path must be even-length ASCII hex.')
    if value == 0xFF:
        path_bytes = 0
    else:
        hash_size = (value >> 6) + 1
        path_bytes = (value & 0x3F) * hash_size
        if hash_size > 3 or path_bytes > 64:
            raise AcceptanceError('Route descriptor is reserved or oversized.')
    if len(path_hex) // 2 != path_bytes:
        raise AcceptanceError('Route path length differs from its descriptor.')
    return min(RADIO_PAYLOAD_LIMIT, SERIAL_CONTENT_LIMIT - SEND_PREFIX - path_bytes)


def diagnostic_capacity(descriptor, path_hex):
    return raw_capacity(descriptor, path_hex) - DIAGNOSTIC_HEADER


def _int(value, low, high):
    return type(value) is int and low <= value <= high


# Input ----------------------------------------------------------------------------

IDENTITY_FIELDS = ('openhopRepeater', 'core', 'companion', 'modemFirmware', 'effectiveConfiguration')
_SOURCE_COMMIT = re.compile(r'[0-9a-f]{40}')
NETWORK_FIELDS = ('listenerBinding', 'networkBoundary', 'accessControl', 'clientSlotPolicy')
TOPOLOGY_FIELDS = ('virtualCompanion', 'bridgeSender', 'modem', 'fabricEgress', 'counterpartRadio', 'source')
OBSERVATION_FIELDS = ('commandOrigin', 'replyDestination', 'enqueueWriteCompletion', 'remoteQuiescence', 'rfReceipt')
BUDGET_FIELDS = {
    'commandSeconds': (1, 86400), 'initializationSeconds': (1, 86400),
    'startupDelayMilliseconds': (0, 86399999), 'taskSeconds': (1, 86400),
    'receiverTaskSeconds': (1, 86400), 'pingResponseSeconds': (1, 86400),
    'listenSeconds': (1, 86400), 'respondSeconds': (1, 86400), 'watchSeconds': (1, 86400),
    'maxEntries': (1, 4096), 'shortResponseSeconds': (1, 86400),
}


def _require_keys(value, name, keys, optional=()):
    if not isinstance(value, dict):
        raise AcceptanceError(f'{name} must be an object.')
    unknown = set(value) - set(keys) - set(optional)
    absent = set(keys) - set(value)
    if unknown or absent:
        raise AcceptanceError(f'{name} has unknown {sorted(unknown)} or absent {sorted(absent)} fields.')
    return value


def load_input(data):
    """Return (context, missing). Structural errors raise; null prerequisites are missing."""
    if not isinstance(data, dict) or data.get('format') != INPUT_FORMAT or data.get('formatVersion') != FORMAT_VERSION:
        raise AcceptanceError('Input is not a version 1 product TCP deployment input; H0-H7 inputs are not accepted.')
    _require_keys(data, 'input', ('format', 'formatVersion', 'run', 'target', 'deployment', 'network',
                                  'interfaces', 'topology', 'channels', 'routes', 'content', 'budgets',
                                  'coordination', 'counterpart', 'controlledErr', 'faults',
                                  'observation', 'products'))
    missing = []

    def need(condition, path, reason):
        if not condition:
            missing.append({'field': path, 'reason': reason})
        return condition

    run = _require_keys(data['run'], 'run', ('runId', 'planRevision', 'executionHost', 'evidenceRoot', 'dataRoot'))
    need(isinstance(run['runId'], str) and re.fullmatch(r'[A-Za-z0-9_.-]{1,64}', run['runId'] or '')
         and not run['runId'].startswith('REPLACE'), 'run.runId', 'unique run identifier')
    if not _int(run['planRevision'], 1, 1 << 31):
        raise AcceptanceError('run.planRevision must be a positive integer.')
    need(isinstance(run['executionHost'], str) and run['executionHost'] and not run['executionHost'].startswith('REPLACE'),
         'run.executionHost', 'machine or guest that runs the products')
    for key in ('evidenceRoot', 'dataRoot'):
        value = run[key]
        if need(isinstance(value, str) and Path(value).is_absolute() and 'REPLACE' not in value,
                f'run.{key}', 'absolute private directory outside the checkout'):
            run[key] = str(_private_directory(value, f'run.{key}'))

    target = _require_keys(data['target'], 'target', ('alias', 'host', 'port', 'addressPolicy', 'resolutionEvidence'),
                           optional=('resolvedAddress',))
    if not isinstance(target['alias'], str) or not re.fullmatch(r'[A-Za-z0-9_.-]{1,64}', target['alias']):
        raise AcceptanceError('target.alias must be a short public label.')
    host = target['host']
    if host is not None and not valid_tcp_host(host):
        raise AcceptanceError('target.host violates the TcpTarget host rules.')
    if need(host is not None, 'target.host', 'explicit endpoint host; there is no default'):
        need(not placeholder_target(host), 'target.host', 'documentation, example or loopback placeholder')
    if target['port'] is not None and not _int(target['port'], 1, 65535):
        raise AcceptanceError('target.port must be an integer in 1..65535.')
    need(target['port'] is not None, 'target.port', 'explicit endpoint port; there is no default')
    if target['addressPolicy'] not in ('literal', 'single-address-verified'):
        raise AcceptanceError('target.addressPolicy must be literal or single-address-verified.')
    if host is not None and target['addressPolicy'] == 'literal' and ip_literal(host) is None:
        raise AcceptanceError('A literal address policy requires an IP literal host.')
    resolved = target.get('resolvedAddress')
    if target['addressPolicy'] == 'single-address-verified':
        if host is not None and ip_literal(host) is not None:
            raise AcceptanceError('The single-address policy requires a DNS host name.')
        if need(resolved is not None, 'target.resolvedAddress', 'the reviewed IP literal for the DNS target'):
            if not isinstance(resolved, str) or ip_literal(resolved) is None or placeholder_target(resolved):
                raise AcceptanceError('target.resolvedAddress must be a non-placeholder IP literal.')
            target['resolvedAddress'] = str(ip_literal(resolved))
    elif resolved is not None:
        raise AcceptanceError('target.resolvedAddress applies only to a DNS target.')

    deployment = _require_keys(data['deployment'], 'deployment', IDENTITY_FIELDS)
    for key in IDENTITY_FIELDS:
        item = _require_keys(deployment[key], f'deployment.{key}', ('value', 'source'))
        need(item['value'] is not None and item['source'] is not None, f'deployment.{key}',
             'current value and its source, or keep it UNKNOWN')
    network = _require_keys(data['network'], 'network', NETWORK_FIELDS + (
        'idleTimeoutSeconds', 'idleWindowLowerBoundSeconds', 'deferredSendSeconds'))
    for key in NETWORK_FIELDS:
        need(network[key] is not None, f'network.{key}', 'redacted deployment fact')
    if network['clientSlotPolicy'] not in (None, 'replace', 'reject', 'unknown'):
        raise AcceptanceError('network.clientSlotPolicy must be replace, reject or unknown.')
    for key in ('idleTimeoutSeconds', 'idleWindowLowerBoundSeconds', 'deferredSendSeconds'):
        if network[key] is not None and not _int(network[key], 1, 86400):
            raise AcceptanceError(f'network.{key} must be null or 1..86400.')
    need(network['idleTimeoutSeconds'] is not None or network['idleWindowLowerBoundSeconds'] is not None,
         'network.idleTimeoutSeconds', 'exact idle timeout or an observed lower bound')

    interfaces = data['interfaces']
    if not isinstance(interfaces, list) or not interfaces:
        raise AcceptanceError('interfaces must list every interface and client of the Companion.')
    products = 0
    for index, item in enumerate(interfaces):
        _require_keys(item, f'interfaces[{index}]', ('name', 'kind', 'role', 'control'))
        if item['kind'] not in ('tcp', 'websocket', 'usb', 'ble', 'proxy', 'client', 'other'):
            raise AcceptanceError('Unknown interface kind.')
        if item['role'] not in ('product', 'other'):
            raise AcceptanceError('Interface role must be product or other.')
        products += item['role'] == 'product'
        if item['role'] == 'other':
            need(item['control'] in ('excluded', 'isolated', 'disabled'), f'interfaces[{index}].control',
                 'exclusion, isolation or disabled state for each other interface')
    if products != 1:
        raise AcceptanceError('Exactly one interface is the product direct TCP listener.')

    topology = _require_keys(data['topology'], 'topology', TOPOLOGY_FIELDS + ('physicallyIndependent',))
    for key in TOPOLOGY_FIELDS:
        need(topology[key] is not None, f'topology.{key}', 'current RF mapping')
    need(topology['physicallyIndependent'] is True, 'topology.physicallyIndependent',
         'counterpart radio is a physically distinct device')
    if topology['modem'] is not None and topology['modem'] == topology['counterpartRadio']:
        raise AcceptanceError('The counterpart cannot be a logical node of the product modem.')

    channels = _require_keys(data['channels'], 'channels', ('productSend', 'productReceive', 'counterpartSend',
                                                         'counterpartReceive', 'sameKeyConfirmed',
                                                         'radioCompatibleConfirmed'))
    for key in ('productSend', 'productReceive', 'counterpartSend', 'counterpartReceive'):
        if channels[key] is not None and not _int(channels[key], 0, 255):
            raise AcceptanceError(f'channels.{key} must be a uint8 local slot.')
        need(channels[key] is not None, f'channels.{key}', 'explicit local slot')
    for key in ('sameKeyConfirmed', 'radioCompatibleConfirmed'):
        need(channels[key] is True, f'channels.{key}', 'operator confirmation; keys are never exported')

    routes = _require_keys(data['routes'], 'routes', ('forward', 'return'))
    for key in ('forward', 'return'):
        route = _require_keys(routes[key], f'routes.{key}', ('descriptor', 'pathHex'))
        if route['descriptor'] is not None:
            raw_capacity(route['descriptor'], route['pathHex'])
        need(route['descriptor'] is not None, f'routes.{key}', 'confirmed route; receive metadata is not a return path')

    content = _require_keys(data['content'], 'content', ('rawDataType',))
    if content['rawDataType'] is not None and not _int(content['rawDataType'], 1, 65535):
        raise AcceptanceError('content.rawDataType must be in 1..65535.')
    need(content['rawDataType'] is not None, 'content.rawDataType', 'synthetic raw data type')

    budgets = _require_keys(data['budgets'], 'budgets', tuple(BUDGET_FIELDS))
    for key, (low, high) in BUDGET_FIELDS.items():
        if budgets[key] is not None and not _int(budgets[key], low, high):
            raise AcceptanceError(f'budgets.{key} must be an integer in {low}..{high}.')
        if key != 'shortResponseSeconds':
            need(budgets[key] is not None, f'budgets.{key}', 'explicit finite budget')
    coordination = _require_keys(data['coordination'], 'coordination', ('receiverGuardSeconds', 'watchdogMarginSeconds'))
    for key in coordination:
        if coordination[key] is not None and not _int(coordination[key], 1, 3600):
            raise AcceptanceError(f'coordination.{key} must be 1..3600.')
        need(coordination[key] is not None, f'coordination.{key}', 'explicit scheduling value')
    _check_budget_consistency(budgets, coordination)

    counterpart = _require_keys(data['counterpart'], 'counterpart', ('role', 'usbPort', 'peerConfig'))
    if counterpart['role'] not in (None, 'usb-cli', 'openhop-peer'):
        raise AcceptanceError('counterpart.role must be usb-cli or openhop-peer.')
    need(counterpart['role'] is not None, 'counterpart.role', 'independent RF counterpart')
    if counterpart['role'] == 'usb-cli':
        port = counterpart['usbPort']
        if port is not None and (not isinstance(port, str) or not port.strip() or '\0' in port):
            raise AcceptanceError('counterpart.usbPort must be an exact serial path.')
        need(port is not None, 'counterpart.usbPort', 'explicitly selected counterpart serial path')
    if counterpart['role'] == 'openhop-peer':
        _check_peer_template(counterpart['peerConfig'], need)

    err = data['controlledErr']
    if err is not None:
        _require_keys(err, 'controlledErr', ('method', 'sendChannel', 'expectedErrorCode', 'justification'))
        if err['method'] != 'unconfigured-send-channel' or not _int(err['sendChannel'], 0, 255):
            raise AcceptanceError('controlledErr supports only a reviewed unconfigured send channel.')
        if err['expectedErrorCode'] is not None and not _int(err['expectedErrorCode'], 0, 255):
            raise AcceptanceError('controlledErr.expectedErrorCode must be null or uint8.')
    faults = data['faults']
    if not isinstance(faults, list):
        raise AcceptanceError('faults must be a list.')
    planned_boundaries = set()
    for index, fault in enumerate(faults):
        _require_keys(fault, f'faults[{index}]', ('method', 'boundary', 'observation'))
        boundary, method, source = fault['boundary'], fault['method'], fault['observation']
        if (not isinstance(boundary, str) or boundary not in FAULT_BOUNDARIES
                or not isinstance(method, str) or not method.strip()
                or not isinstance(source, str) or source not in INDEPENDENT_SOURCES):
            raise AcceptanceError('Each fault needs a tcp-disconnect or modem-loss boundary, a method and an independent observation source.')
        if boundary in planned_boundaries:
            raise AcceptanceError('Plan one fault method per boundary.')
        planned_boundaries.add(boundary)

    observation = _require_keys(data['observation'], 'observation', OBSERVATION_FIELDS)
    for key in OBSERVATION_FIELDS:
        if observation[key] is not None and observation[key] not in INDEPENDENT_SOURCES:
            raise AcceptanceError(f'observation.{key} must be an independent source, not {observation[key]!r}.')
        need(observation[key] is not None, f'observation.{key}', 'independent observation method')

    product = _require_keys(data['products'], 'products', ('cliBundle', 'cliSourceCommit', 'app', 'appSourceCommit'))
    for key in ('cliBundle', 'app'):
        if product[key] is not None and not Path(product[key]).is_absolute():
            raise AcceptanceError(f'products.{key} must be absolute.')
    for key in ('cliSourceCommit', 'appSourceCommit'):
        if product[key] is not None and (
                not isinstance(product[key], str) or not _SOURCE_COMMIT.fullmatch(product[key])):
            raise AcceptanceError(f'products.{key} must be a full commit SHA.')
    need(product['cliBundle'] is not None and product['cliSourceCommit'] is not None,
         'products.cli', 'complete native CLI bundle and its source commit')
    need(product['app'] is not None and product['appSourceCommit'] is not None,
         'products.app', 'complete signed Release App and its source commit')

    context = {
        'runId': run['runId'], 'planRevision': run['planRevision'], 'executionHost': run['executionHost'],
        'evidenceRoot': run['evidenceRoot'], 'dataRoot': run['dataRoot'],
        'target': dict(target), 'budgets': dict(budgets), 'coordination': dict(coordination),
        'channels': dict(channels), 'routes': json.loads(json.dumps(routes)), 'content': dict(content),
        'counterpart': {'role': counterpart['role'], 'usbPort': counterpart['usbPort']},
        'controlledErr': err, 'faults': faults, 'observation': dict(observation),
        'network': dict(network),
        'interfaces': [{'name': i['name'], 'role': i['role']} for i in interfaces],
    }
    deployment_facts = {k: data[k] for k in ('deployment', 'network', 'interfaces', 'topology')}
    # A historical delay measurement sets a case budget, rather than changing
    # the deployment. Keep the original digest for plans with no measurement.
    deployment_facts['network'] = {**network, 'deferredSendSeconds': None}
    deployment_facts['target'] = {'alias': target['alias'], 'host': host, 'port': target['port']}
    if resolved is not None:
        deployment_facts['target']['resolvedAddress'] = target['resolvedAddress']
    context['deploymentDigest'] = sha256(canonical(deployment_facts))
    return context, missing, data


def _check_budget_consistency(b, c):
    def known(*keys):
        return all(b[k] is not None for k in keys)
    if known('startupDelayMilliseconds', 'initializationSeconds') and \
            b['startupDelayMilliseconds'] >= b['initializationSeconds'] * 1000:
        raise AcceptanceError('Startup delay must be less than the initialization budget.')
    if known('pingResponseSeconds', 'taskSeconds') and b['pingResponseSeconds'] > b['taskSeconds']:
        raise AcceptanceError('The PING response budget cannot exceed the task budget.')
    if known('shortResponseSeconds', 'pingResponseSeconds') and b['shortResponseSeconds'] >= b['pingResponseSeconds']:
        raise AcceptanceError('The short response budget must be shorter than the normal PING budget.')
    guard = c['receiverGuardSeconds']
    for key in ('listenSeconds', 'respondSeconds'):
        if guard is not None and known(key, 'taskSeconds') and b[key] < guard + b['taskSeconds']:
            raise AcceptanceError(f'budgets.{key} must cover the receiver guard plus the initiator task.')
        if known(key, 'receiverTaskSeconds', 'initializationSeconds') and \
                b['receiverTaskSeconds'] < b['initializationSeconds'] + b[key]:
            raise AcceptanceError('The receiver task must cover initialization and its finite window.')


def _check_peer_template(template, need):
    if not need(template is not None, 'counterpart.peerConfig', 'development peer configuration template'):
        return
    if not isinstance(template, dict):
        raise AcceptanceError('counterpart.peerConfig must be an object.')
    allowed = {'baseUrl', 'companionName', 'endpointLabel', 'jwt', 'apiKey', 'tcpPort',
               'idleTimeoutSeconds', 'idleWindowLowerBoundSeconds', 'idleWindowEvidence',
               'sendConfirmationSeconds', 'companionDistinctFromTarget'}
    if set(template) - allowed:
        raise AcceptanceError('Peer template has unsupported fields; datagram arguments are generated.')
    for key in ('jwt', 'apiKey'):
        reference = template.get(key)
        if reference is not None and (not isinstance(reference, dict) or set(reference) != {'env'}
                                      or not isinstance(reference['env'], str)):
            raise AcceptanceError('Peer secrets must be environment references only.')
    need(template.get('companionDistinctFromTarget') is True, 'counterpart.peerConfig.companionDistinctFromTarget',
         'the peer uses a different Companion and modem from the product target')
    need(template.get('idleTimeoutSeconds') is not None or template.get('idleWindowLowerBoundSeconds') is not None,
         'counterpart.peerConfig.idle', 'peer idle timeout or verified window')


# Product identity -----------------------------------------------------------------

def _validate_bundle_link(directory, path, target):
    destination = path.parent / target
    label = path.relative_to(directory)
    if not destination.is_relative_to(directory):
        raise AcceptanceError(f'Bundle link {label} points outside the bundle.')
    resolved = directory
    try:
        # Check each component so a path cannot leave the bundle and re-enter it.
        for component in destination.relative_to(directory).parts:
            resolved = (resolved / component).resolve(strict=True)
            if not resolved.is_relative_to(directory):
                raise AcceptanceError(f'Bundle link {label} points outside the bundle.')
    except (OSError, RuntimeError) as error:
        raise AcceptanceError(f'Bundle link {label} does not resolve to an existing path.') from error


def inventory(directory):
    """Hash bundle files and record only links confined to the same tree."""
    directory = Path(directory)
    if not directory.is_dir():
        raise AcceptanceError(f'{directory} is not a bundle directory.')
    directory = directory.resolve()
    files = {}
    for path in sorted(directory.rglob('*')):
        relative = str(path.relative_to(directory))
        if path.is_symlink():
            target = os.readlink(path)
            _validate_bundle_link(directory, path, target)
            files[relative] = 'symlink:' + target
        elif path.is_file():
            files[relative] = sha256(path.read_bytes())
    return files


def peer_source_hashes():
    hashes = {}
    for prefix in PEER_SOURCES:
        for path in sorted((ROOT / prefix).rglob('*.dart')):
            hashes[str(path.relative_to(ROOT))] = sha256(path.read_bytes())
    return hashes


def product_identity(data):
    products = data['products']
    identity = {}
    if products['cliBundle'] is not None and Path(products['cliBundle']).is_dir():
        files = inventory(products['cliBundle'])
        if 'bin/meshctl' not in files or any(not k.startswith(('bin/', 'lib/')) for k in files):
            raise AcceptanceError('The CLI bundle must be a complete bin/lib native bundle with bin/meshctl.')
        identity['cli'] = {'bundle': products['cliBundle'], 'sourceCommit': products['cliSourceCommit'],
                           'inventory': files, 'inventorySha256': sha256(canonical(files))}
    if products['app'] is not None and Path(products['app']).is_dir():
        files = inventory(products['app'])
        if 'Contents/MacOS/Meshchan' not in files:
            raise AcceptanceError('The App path must be a complete Meshchan.app bundle.')
        identity['app'] = {'bundle': products['app'], 'sourceCommit': products['appSourceCommit'],
                           'inventory': files, 'inventorySha256': sha256(canonical(files))}
    return identity


def _planned_app_inventory_digest(plan):
    app = plan['products'].get('app')
    if app is None:
        return None
    files = app.get('inventory') if isinstance(app, dict) else None
    if not isinstance(files, dict) or sha256(canonical(files)) != app.get('inventorySha256'):
        raise AcceptanceError('Planned App inventory does not match its SHA-256 digest.')
    return app['inventorySha256']


def _case_products(case):
    products = {'app'} if case['kind'] == 'app' else set()
    for invocation in case.get('invocations') or []:
        products.add({'meshctl': 'cli', 'openhop-peer': 'peer'}[invocation['tool']])
    return products


def _has_source_commit(product):
    commit = product.get('sourceCommit')
    return isinstance(commit, str) and _SOURCE_COMMIT.fullmatch(commit) is not None


def _same_product(key, left, right):
    a, b = left.get(key, {}), right.get(key, {})
    if key == 'peer':
        return bool(a.get('sources')) and a['sources'] == b.get('sources')
    return (_has_source_commit(a) and a['sourceCommit'] == b.get('sourceCommit')
            and bool(a.get('inventorySha256')) and a['inventorySha256'] == b.get('inventorySha256'))


# Case catalog ---------------------------------------------------------------------

# kind: receipt (operator/server evidence), cli (executed here), app (GUI receipt
# with an optional executed counterpart), local (reused 2B.2-2B.4 evidence).
CATALOG = [
    {'base': 'G0-metadata', 'kind': 'receipt', 'receipt': 'metadata', 'touches': False,
     'title': 'Current deployment metadata from read-only management or configuration'},
    {'base': 'G1-exclusive-start', 'kind': 'receipt', 'receipt': 'exclusive-start', 'touches': False,
     'title': 'Exclusive, known-quiescent start with every other interface excluded'},
    *[{'base': f'O{n}-{name}', 'kind': 'receipt', 'receipt': 'ownership', 'scenario': n, 'touches': True,
       'title': title} for n, name, title in (
        (1, 'running-command', 'A command still running when B is admitted'),
        (2, 'queued-reply', 'A reply queued but unwritten when B is admitted'),
        (3, 'check-then-diagnostic', 'Normal Check followed by a Diagnostic'),
        (4, 'manual-retry', 'Manual retry after timeout or cancel with unresolved work'),
        (5, 'cross-interface', 'Activity on another interface or client'))],
    {'base': 'O6-local-late-events', 'kind': 'local', 'touches': False,
     'title': 'Pure local late events stay with their attempt (2B.2-2B.4 evidence)'},
    {'base': 'C1-info', 'kind': 'cli', 'flow': 'single', 'touches': True, 'title': 'Product CLI Info'},
    {'base': 'C2-watch', 'kind': 'cli', 'flow': 'single', 'touches': True, 'title': 'Product CLI finite Watch'},
    {'base': 'C3-send', 'kind': 'cli', 'flow': 'receiver-first', 'touches': True, 'rf': True,
     'title': 'Product raw send with OK, received by the counterpart'},
    {'base': 'C4-send-err', 'kind': 'cli', 'flow': 'single', 'touches': True,
     'title': 'Product raw send that the service rejects with ERR'},
    {'base': 'C5-listen', 'kind': 'cli', 'flow': 'receiver-first', 'touches': True, 'rf': True,
     'title': 'Product listen retrieves a counterpart datagram'},
    {'base': 'C6-ping', 'kind': 'cli', 'flow': 'receiver-first', 'touches': True, 'rf': True,
     'title': 'Product PING with exact PONG from the counterpart'},
    {'base': 'C7-respond', 'kind': 'cli', 'flow': 'receiver-first', 'touches': True, 'rf': True,
     'title': 'Product responder answers an empty-content counterpart PING'},
    {'base': 'C8-ping-boundary', 'kind': 'cli', 'flow': 'receiver-first', 'touches': True, 'rf': True,
     'title': 'Product PING at the route content boundary'},
    {'base': 'C9-ping-recorded', 'kind': 'cli', 'flow': 'recorded', 'touches': True, 'rf': True,
     'title': 'Recorded product PING, then History and safe export'},
    {'base': 'C10-response-timeout', 'kind': 'cli', 'flow': 'receiver-first', 'touches': True, 'rf': True,
     'title': 'Product PING whose response budget expires before PONG'},
    {'base': 'C11-cancel', 'kind': 'cli', 'flow': 'cancel-after-pong', 'touches': True, 'rf': True,
     'title': 'Active product responder canceled with SIGINT'},
    {'base': 'C12-fault', 'kind': 'cli', 'flow': 'single', 'touches': True,
     'title': 'Authorized disconnect or modem-loss boundary during Watch'},
    {'base': 'A1-app-check', 'kind': 'app', 'touches': True, 'title': 'Signed App TCP Check'},
    {'base': 'A2-app-diagnostic', 'kind': 'app', 'touches': True, 'rf': True,
     'title': 'Signed App recorded Ping after Check, with History'},
    {'base': 'A3-app-cancel', 'kind': 'app', 'touches': True, 'title': 'Signed App Cancel of an active attempt'},
    {'base': 'A4-app-quit', 'kind': 'app', 'touches': True, 'title': 'Signed App normal Quit with active work'},
]
CASE_DEPENDENCIES = {
    'C1-info': ['G1-exclusive-start'], 'C2-watch': ['G1-exclusive-start'],
    'C4-send-err': ['G1-exclusive-start'], 'C12-fault': ['G1-exclusive-start'],
    'A1-app-check': ['G1-exclusive-start'], 'A2-app-diagnostic': ['A1-app-check'],
    'A3-app-cancel': ['G1-exclusive-start'], 'A4-app-quit': ['G1-exclusive-start'],
}
for _entry in CATALOG:
    if _entry.get('rf'):
        CASE_DEPENDENCIES.setdefault(_entry['base'], ['G1-exclusive-start', 'C1-info'])
CLI_OPERATIONS = {
    'C1-info': ('info', None), 'C2-watch': ('watch', None), 'C3-send': ('send', 'listen'),
    'C4-send-err': ('send', None), 'C5-listen': ('listen', 'send'), 'C6-ping': ('ping', 'respond'),
    'C7-respond': ('respond', 'ping'), 'C8-ping-boundary': ('ping', 'respond'),
    'C9-ping-recorded': ('ping', 'respond'), 'C10-response-timeout': ('ping', 'respond'),
    'C11-cancel': ('respond', 'ping'), 'C12-fault': ('watch', None),
    'A2-app-diagnostic': (None, 'respond'),
}
EXPECTED_PRODUCT_EXIT = {'C4-send-err': 69, 'C10-response-timeout': 69, 'C11-cancel': 130, 'C12-fault': 69}


def _synthetic(length):
    """Synthetic content with NUL, framing markers and non-UTF-8 bytes."""
    head = bytes([0x00, 0x11, 0x13, 0x3C, 0x3E, 0x80, 0xFF])
    return (head + secrets.token_bytes(max(0, length - len(head))))[:length].hex()


def _identity_pair(used):
    pair = []
    while len(pair) < 2:
        value = secrets.randbelow(0xFFFFFFFE) + 1
        if value not in used:
            used.add(value)
            pair.append(value)
    return pair


def case_requirements(entry, context, missing, identity):
    """Map missing input fields to the cases they actually block."""
    fields = {m['field'] for m in missing}

    def any_prefix(*prefixes):
        return sorted(f for f in fields if f.startswith(prefixes))
    base = entry['base']
    if entry['kind'] in ('receipt', 'local'):
        if entry.get('receipt') == 'ownership':
            return any_prefix('target.', 'observation.', 'interfaces')
        if entry.get('receipt') == 'exclusive-start':
            return any_prefix('target.', 'interfaces', 'observation.remoteQuiescence')
        return []
    blocked = any_prefix('run.', 'target.', 'budgets.commandSeconds', 'budgets.initializationSeconds',
                         'budgets.startupDelayMilliseconds', 'coordination.watchdogMarginSeconds',
                         'interfaces', 'network.clientSlotPolicy')
    if entry['kind'] == 'cli' and ('cli' not in identity or 'products.cli' in fields):
        blocked.append('products.cli')
    if entry['kind'] == 'app':
        if 'app' not in identity or 'products.app' in fields:
            blocked.append('products.app')
        if (base == 'A2-app-diagnostic' and context['counterpart']['role'] == 'usb-cli'
                and ('cli' not in identity or 'products.cli' in fields)):
            blocked.append('products.cli')
    if base not in ('C1-info', 'C2-watch', 'C12-fault', 'A1-app-check', 'A3-app-cancel', 'A4-app-quit'):
        blocked += any_prefix('budgets.taskSeconds', 'budgets.maxEntries')
    if base in ('C2-watch', 'C12-fault'):
        blocked += any_prefix('budgets.watchSeconds')
    if entry.get('rf'):
        blocked += any_prefix('topology.', 'channels.', 'routes.', 'counterpart.', 'content.',
                              'coordination.receiverGuardSeconds', 'budgets.receiverTaskSeconds',
                              'budgets.pingResponseSeconds', 'budgets.listenSeconds', 'budgets.respondSeconds',
                              'observation.rfReceipt')
    if base == 'C4-send-err':
        blocked += any_prefix('content.', 'routes.forward')
        if context['controlledErr'] is None:
            blocked.append('controlledErr')
    if base == 'C10-response-timeout':
        short = context['budgets']['shortResponseSeconds']
        deferred = context['network']['deferredSendSeconds']
        if short is None:
            blocked.append('budgets.shortResponseSeconds')
        if deferred is None:
            blocked.append('network.deferredSendSeconds')
        if short is not None and deferred is not None and short >= deferred:
            raise AcceptanceError('C10 needs a response budget shorter than the measured send deferral.')
    if base == 'C12-fault' and not context['faults']:
        blocked.append('faults')
    return sorted(set(blocked))


def build_case(entry, context, identity, missing, used, peer_dir, suffix=''):
    base = entry['base']
    case = {'id': base + suffix, 'base': base, 'kind': entry['kind'], 'title': entry['title'],
            'touchesCompanion': entry['touches'], 'dependsOn': CASE_DEPENDENCIES.get(base, []),
            'missing': case_requirements(entry, context, missing, identity)}
    for key in ('receipt', 'scenario', 'flow'):
        if key in entry:
            case[key] = entry[key]
    case['ready'] = not case['missing']
    if entry['kind'] == 'cli' or base == 'A2-app-diagnostic':
        case['invocations'] = None
        case['sendLimit'] = None
        if case['ready']:
            recipe = make_recipe(base, context, used)
            case['recipe'] = recipe
            case['invocations'] = build_invocations(case, recipe, context, identity, peer_dir)
            case['sendLimit'] = sum(i['sendLimit'] for i in case['invocations'])
            case['inboxLimit'] = sum(i['inboxLimit'] for i in case['invocations'] if i['role'] == 'product')
    if entry['kind'] == 'app' and case['ready']:
        # The GUI attempt's own sends count against the plan and the authorization.
        case['appSendLimit'] = APP_SEND_LIMITS[base]
        case['sendLimit'] = (case.get('sendLimit') or 0) + case['appSendLimit']
        case.setdefault('inboxLimit', 0)
    return case


def make_recipe(base, context, used):
    b = context['budgets']
    routes = context['routes']
    product_op, counterpart_op = CLI_OPERATIONS[base]
    recipe = {'productOperation': product_op, 'counterpartOperation': counterpart_op}
    if 'ping' in (product_op, counterpart_op) or base == 'A2-app-diagnostic':
        # For A2 the operator enters ids[0] as the App's local ID, ids[1] as its
        # peer ID, and the content, in the normal Diagnostics form.
        recipe['ids'] = _identity_pair(used)
        capacity = min(diagnostic_capacity(**_route(routes['forward'])),
                       diagnostic_capacity(**_route(routes['return'])))
        length = {'C7-respond': 0, 'C8-ping-boundary': capacity, 'C11-cancel': 0}.get(base, min(15, capacity))
        recipe['content'] = {'hex': _synthetic(length), 'bytes': length, 'capacity': capacity,
                             'rule': 'min(forward, return) diagnostic capacity'}
    if base in ('C3-send', 'C4-send-err', 'C5-listen'):
        route = routes['forward'] if base != 'C5-listen' else routes['return']
        capacity = raw_capacity(**_route(route))
        recipe['content'] = {'hex': _synthetic(min(15, capacity)), 'bytes': min(15, capacity),
                             'capacity': capacity, 'rule': 'raw capacity of the sending route'}
    recipe['responseSeconds'] = b['shortResponseSeconds'] if base == 'C10-response-timeout' else b['pingResponseSeconds']
    recipe['maxResponses'] = 2 if base == 'C11-cancel' else 1
    recipe['recorded'] = base in ('C9-ping-recorded',)
    if base == 'C4-send-err':
        recipe['sendChannel'] = context['controlledErr']['sendChannel']
    return recipe


def _route(route):
    return {'descriptor': route['descriptor'], 'path_hex': route['pathHex']}


def datagram_params(operation, side, context, recipe):
    ch, routes, b = context['channels'], context['routes'], context['budgets']
    send_slot = ch['productSend'] if side == 'product' else ch['counterpartSend']
    if side == 'product' and 'sendChannel' in recipe:
        send_slot = recipe['sendChannel']
    receive_slot = ch['productReceive'] if side == 'product' else ch['counterpartReceive']
    route = routes['forward'] if side == 'product' else routes['return']
    params = []
    if operation in ('send', 'ping', 'respond'):
        params += [f'--send-channel={send_slot}', f"--route-descriptor={route['descriptor']}",
                   f"--path-hex={route['pathHex']}"]
    if operation in ('listen', 'ping', 'respond'):
        params += [f'--receive-channel={receive_slot}', f"--max-entries={b['maxEntries']}"]
    if operation in ('send', 'listen'):
        params.append(f"--data-type={context['content']['rawDataType']}")
    if operation == 'send':
        params.append('--payload-hex=' + recipe['content']['hex'])
    if operation == 'ping':
        params += ['--content-hex=' + recipe['content']['hex'], f"--response-timeout={recipe['responseSeconds']}"]
    if operation in ('ping', 'respond'):
        local, peer = recipe['ids'] if side == 'product' else recipe['ids'][::-1]
        params += [f'--local-id={local}', f'--peer-id={peer}']
    if operation == 'listen':
        params.append(f"--duration={b['listenSeconds']}")
    if operation == 'respond':
        params += [f"--duration={b['respondSeconds']}", f"--max-responses={recipe['maxResponses']}"]
    return params


def _session_options(b):
    return [f"--timeout={b['commandSeconds']}", f"--init-timeout={b['initializationSeconds']}",
            f"--startup-delay={b['startupDelayMilliseconds']}"]


def _connection_host(target):
    return target.get('resolvedAddress') or target['host']


def build_invocations(case, recipe, context, identity, peer_dir, write=True):
    """Build argv from a recipe. With write=False, compare retained peer configs instead."""
    b, t = context['budgets'], context['target']
    margin = context['coordination']['watchdogMarginSeconds']
    executable = None
    if 'cli' in identity:
        executable = str(Path(identity['cli']['bundle']) / 'bin/meshctl')
    tcp = [f"--tcp-host={_connection_host(t)}", f"--tcp-port={t['port']}"]
    data_root = Path(context['dataRoot'])
    invocations = []
    product_op, counterpart_op = recipe['productOperation'], recipe['counterpartOperation']
    base = case['base']

    def task_for(operation):
        return b['receiverTaskSeconds'] if operation in ('listen', 'respond') else b['taskSeconds']

    if product_op in ('info', 'watch'):
        argv = [executable, product_op, *tcp, '--json', *_session_options(b)]
        watchdog = b['initializationSeconds'] + margin
        if product_op == 'watch':
            argv.append(f"--duration={b['watchSeconds']}")
            watchdog += b['watchSeconds']
        invocations.append({'role': 'product', 'label': 'P', 'operation': product_op, 'tool': 'meshctl',
                            'argv': argv, 'expectedExit': EXPECTED_PRODUCT_EXIT.get(base, 0),
                            'watchdogSeconds': watchdog})
    elif product_op is not None:
        argv = [executable, f"--data-dir={data_root / case['id'] / 'product'}", 'datagram', product_op, *tcp,
                '--json', *_session_options(b), f'--task-timeout={task_for(product_op)}',
                *datagram_params(product_op, 'product', context, recipe)]
        if recipe['recorded']:
            argv.append('--record')
        invocations.append({'role': 'product', 'label': 'P', 'operation': product_op, 'tool': 'meshctl',
                            'argv': argv, 'expectedExit': EXPECTED_PRODUCT_EXIT.get(base, 0),
                            'watchdogSeconds': task_for(product_op) + margin, 'recorded': recipe['recorded']})
    if counterpart_op is not None:
        params = datagram_params(counterpart_op, 'counterpart', context, recipe)
        role = context['counterpart']['role']
        task = task_for(counterpart_op)
        if role == 'usb-cli':
            argv = [executable, f"--data-dir={data_root / case['id'] / 'counterpart'}", 'datagram', counterpart_op,
                    '--port=' + context['counterpart']['usbPort'], '--json', *_session_options(b),
                    f'--task-timeout={task}', *params]
            tool, config_sha = 'meshctl', None
        else:
            config = dict(context['peerTemplate'])
            config.pop('companionDistinctFromTarget', None)
            config['session'] = {'commandSeconds': b['commandSeconds'], 'initializationSeconds': b['initializationSeconds'],
                                 'startupDelayMilliseconds': b['startupDelayMilliseconds'], 'taskSeconds': task}
            config['datagramArguments'] = params
            if counterpart_op == 'listen':
                config['expectedPayloadHex'] = recipe['content']['hex']
            path = Path(peer_dir) / f"{case['id']}-counterpart.json"
            content = (json.dumps(config, indent=2, sort_keys=True) + '\n').encode()
            if write:
                path.write_bytes(content)
            elif not path.exists() or path.read_bytes() != content:
                raise AcceptanceError('Peer configuration differs from its recipe.')
            argv = [DART, 'run', str(PEER), '--config', str(path), counterpart_op]
            tool, config_sha = 'openhop-peer', sha256(content)
        invocations.append({'role': 'counterpart', 'label': 'X', 'operation': counterpart_op, 'tool': tool,
                            'argv': argv, 'configSha256': config_sha, 'expectedExit': 0,
                            'watchdogSeconds': task + margin})
    if recipe['recorded']:
        data_dir = f"--data-dir={data_root / case['id'] / 'product'}"
        invocations.append({'role': 'followup', 'label': 'H1', 'operation': 'history-list', 'tool': 'meshctl',
                            'argv': [executable, data_dir, 'history', 'list', '--json'], 'expectedExit': 0,
                            'watchdogSeconds': margin})
        invocations.append({'role': 'followup', 'label': 'H2', 'operation': 'history-export', 'tool': 'meshctl',
                            'argv': [executable, data_dir, 'history', 'export'], 'expectedExit': 0,
                            'watchdogSeconds': margin})
    for invocation in invocations:
        sends, inbox = derive_limits(invocation)
        invocation['sendLimit'], invocation['inboxLimit'] = sends, inbox
    return invocations


# Option parsing and send derivation ------------------------------------------------

_COMMON = {'json', 'verbose', 'timeout', 'init-timeout', 'startup-delay', 'task-timeout'}
_BUSINESS = {
    'send': {'send-channel', 'route-descriptor', 'path-hex', 'data-type', 'payload-hex'},
    'listen': {'receive-channel', 'max-entries', 'data-type', 'duration'},
    'ping': {'send-channel', 'route-descriptor', 'path-hex', 'receive-channel', 'max-entries',
             'local-id', 'peer-id', 'content-hex', 'response-timeout'},
    'respond': {'send-channel', 'route-descriptor', 'path-hex', 'receive-channel', 'max-entries',
                'local-id', 'peer-id', 'duration', 'max-responses'},
}


def _options(arguments, allowed):
    values = {}
    for argument in arguments:
        if argument in ('--json', '--verbose', '--record'):
            name, value = argument[2:], True
        else:
            match = re.fullmatch(r'--([a-z-]+)=(.*)', argument, re.DOTALL)
            if match is None:
                raise AcceptanceError('Require canonical --name=value options.')
            name, value = match.groups()
        if name in values or name not in allowed:
            raise AcceptanceError(f'Duplicate or unsupported option --{name}.')
        values[name] = value
    return values


def derive_limits(invocation):
    """Derive the application send ceiling and inbox entry ceiling from actual argv."""
    argv, operation = invocation['argv'], invocation['operation']
    if not isinstance(argv, list) or not all(isinstance(a, str) for a in argv):
        raise AcceptanceError('Invocation argv must be a list of strings.')
    if invocation['tool'] == 'openhop-peer':
        arguments = _peer_arguments(invocation)
        values = _options(arguments, _BUSINESS[operation])
    elif operation in ('info', 'watch'):
        values = _options(argv[2:], {'tcp-host', 'tcp-port', 'json', 'timeout', 'init-timeout',
                                     'startup-delay', 'duration'})
        if argv[1] != operation:
            raise AcceptanceError('Info/Watch argv names the wrong command.')
        return 0, 0
    elif operation in ('history-list', 'history-export'):
        if argv[2:4] != ['history', operation.split('-')[1]]:
            raise AcceptanceError('History argv names the wrong command.')
        return 0, 0
    else:
        if argv[2:4] != ['datagram', operation] or not argv[1].startswith('--data-dir='):
            raise AcceptanceError('Datagram argv must use an isolated data directory and its operation.')
        connection = {'tcp-host', 'tcp-port'} if invocation['role'] == 'product' else {'port'}
        extra = {'record'} if invocation.get('recorded') else set()
        values = _options(argv[4:], _COMMON | connection | _BUSINESS[operation] | extra)
        if invocation['role'] == 'product' and not {'tcp-host', 'tcp-port'} <= set(values):
            raise AcceptanceError('Product datagrams require the explicit TCP pair.')
    inbox = int(values['max-entries']) if 'max-entries' in values else 0
    if operation == 'listen':
        return 0, inbox
    if operation == 'respond':
        responses = values.get('max-responses')
        if not isinstance(responses, str) or not re.fullmatch(r'[1-9][0-9]*', responses):
            raise AcceptanceError('Responders require an explicit response limit.')
        return int(responses), inbox
    return 1, inbox


def _peer_arguments(invocation):
    argv = invocation['argv']
    if (len(argv) != 6 or argv[0] != DART or argv[1] != 'run' or Path(argv[2]).resolve() != PEER.resolve()
            or argv[3] != '--config' or not Path(argv[4]).is_absolute() or argv[5] != invocation['operation']):
        raise AcceptanceError('Require the source-only development peer command.')
    content = Path(argv[4]).read_bytes()
    if sha256(content) != invocation.get('configSha256'):
        raise AcceptanceError('Peer configuration changed after planning.')
    config = json.loads(content)
    arguments = config.get('datagramArguments')
    if not isinstance(arguments, list) or not all(isinstance(a, str) for a in arguments):
        raise AcceptanceError('Peer configuration lacks datagram arguments.')
    return arguments


# Prepare / validate ----------------------------------------------------------------

def prepare(input_path, output):
    data, raw = read_json(input_path)
    context, missing, data = load_input(data)
    output = _private_directory(output, 'Plan output')
    identity = product_identity(data)
    for key, label in (('cli', 'products.cli'), ('app', 'products.app')):
        if key not in identity and not any(m['field'] == label for m in missing):
            missing.append({'field': label, 'reason': 'bundle path is not a directory'})
    if data['counterpart']['role'] == 'openhop-peer':
        context['peerTemplate'] = data['counterpart']['peerConfig']
        identity['peer'] = {'sources': peer_source_hashes()}
    output.mkdir(parents=True, exist_ok=False)
    peer_dir = output / 'peer-configs'
    peer_dir.mkdir()
    used = set()
    cases = [build_case(entry, context, identity, missing, used, peer_dir) for entry in CATALOG]
    plan = {'format': PLAN_FORMAT, 'formatVersion': FORMAT_VERSION, 'createdUtc': utc(),
            'status': 'draft' if missing else 'reviewable', 'inputSha256': sha256(raw),
            'parentPlanSha256': None, 'retestOf': None, 'context': context,
            'products': identity, 'missing': missing, 'cases': cases,
            'maximumApplicationSends': sum(c.get('sendLimit') or 0 for c in cases),
            'ledgerBaseline': LEDGER_BASELINE}
    write_plan(output, plan)
    return output / 'plan.json'


def write_plan(output, plan):
    path = Path(output) / 'plan.json'
    path.write_text(json.dumps(plan, indent=2, sort_keys=True) + '\n')
    lines = ['# Reviewable product TCP acceptance commands. Do not paste these into a shell.',
             '# Run each case with tcp_deployment_acceptance.py execute after its gates and',
             '# your authorization file cover it. Receivers start first; a scheduling guard',
             '# is not readiness. Never rerun a case in place; use retest.',
             f"# Plan status: {plan['status']}"]
    for case in plan['cases']:
        lines.append(f"\n# {case['id']} [{case['kind']}] {case['title']}")
        if case['dependsOn']:
            lines.append('# depends on: ' + ', '.join(case['dependsOn']))
        if not case['ready']:
            lines.append('# BLOCKED, missing: ' + ', '.join(case['missing']))
        for invocation in case.get('invocations') or []:
            lines.append(f"# {invocation['label']} {invocation['role']} {invocation['operation']} "
                         f"expected exit {invocation['expectedExit']}, sends <= {invocation['sendLimit']}, "
                         f"inbox entries <= {invocation['inboxLimit']}")
            lines.append(shlex.join(invocation['argv']))
    (Path(output) / 'commands.txt').write_text('\n'.join(lines) + '\n')
    (Path(output) / 'missing.json').write_text(json.dumps(plan['missing'], indent=2) + '\n')


def load_plan(path):
    plan, raw = read_json(path, 8 * MAX_INPUT_BYTES)
    if not isinstance(plan, dict) or plan.get('format') != PLAN_FORMAT or plan.get('formatVersion') != FORMAT_VERSION:
        raise AcceptanceError('Not a version 1 product TCP deployment plan; H0-H7 plans are not accepted.')
    return plan, sha256(raw)


def validate_plan(plan, only=None):
    """Offline: rebuild every ready case from its recipe and compare it byte for byte."""
    if not any(item['field'] == 'run.evidenceRoot' for item in plan['missing']):
        _planned_evidence_root(plan)
    _planned_app_inventory_digest(plan)
    known = {entry['base']: entry for entry in CATALOG}
    seen = set()
    report = {}
    total = 0
    for case in plan['cases']:
        if case['id'] in seen or case['base'] not in known:
            raise AcceptanceError('Duplicate or unknown case.')
        seen.add(case['id'])
        if only is not None and case['id'] != only:
            continue
        entry = known[case['base']]
        if case['kind'] != entry['kind'] or case['dependsOn'] != CASE_DEPENDENCIES.get(case['base'], []):
            raise AcceptanceError(f"{case['id']} changed its kind or dependencies.")
        if case['ready'] != (not case['missing']):
            raise AcceptanceError(f"{case['id']} readiness disagrees with its missing list.")
        if case['kind'] == 'app' and case['ready'] and case.get('appSendLimit') != APP_SEND_LIMITS[case['base']]:
            raise AcceptanceError(f"{case['id']} App send allocation differs from the catalog.")
        if case.get('invocations'):
            rebuilt = _rebuild(case, plan)
            if rebuilt != case['invocations']:
                raise AcceptanceError(f"{case['id']} argv, budgets or limits differ from its recipe.")
            if sum(i['sendLimit'] for i in rebuilt) + case.get('appSendLimit', 0) != case['sendLimit']:
                raise AcceptanceError(f"{case['id']} declared send limit differs from its argv.")
            _check_content(case)
        if case['ready'] and any(not _has_source_commit(plan['products'].get(key, {}))
                                 for key in _case_products(case) - {'peer'}):
            raise AcceptanceError(f"{case['id']} needs a source commit for each product.")
        total += case.get('sendLimit') or 0
        report[case['id']] = {'kind': case['kind'], 'ready': case['ready'], 'missing': case['missing'],
                              'sendLimit': case.get('sendLimit'), 'inboxLimit': case.get('inboxLimit'),
                              'dependsOn': case['dependsOn']}
    if only is None and total != plan['maximumApplicationSends']:
        raise AcceptanceError('Plan send ceiling differs from the sum of its cases.')
    if only is not None and not report:
        raise AcceptanceError('Unknown case.')
    return report


def _rebuild(case, plan):
    peer_dir = None
    for invocation in case['invocations']:
        if invocation['tool'] == 'openhop-peer':
            peer_dir = Path(invocation['argv'][4]).parent
            _peer_arguments(invocation)
    return build_invocations(case, case['recipe'], plan['context'], plan['products'], peer_dir, write=False)


def _check_content(case):
    content = case['recipe'].get('content')
    if content is None:
        return
    if not re.fullmatch(r'(?:[0-9a-f]{2})*', content['hex']) or len(content['hex']) // 2 != content['bytes']:
        raise AcceptanceError('Recorded content count differs from the content bytes.')
    if content['bytes'] > content['capacity']:
        raise AcceptanceError('Content exceeds the route capacity.')
    if case['base'] == 'C8-ping-boundary' and content['bytes'] != content['capacity']:
        raise AcceptanceError('The boundary case must use the computed route capacity.')
    if case['base'] in ('C7-respond', 'C11-cancel') and content['bytes'] != 0:
        raise AcceptanceError('This case uses explicit empty content.')


def retest(plan_path, case_id, output, reason):
    plan, plan_sha = load_plan(plan_path)
    validate_plan(plan)
    case = next((c for c in plan['cases'] if c['id'] == case_id), None)
    if case is None or case['kind'] not in ('cli', 'app') or not case['ready']:
        raise AcceptanceError('Only a ready CLI or App case can be retested.')
    if not isinstance(reason, str) or not reason.strip():
        raise AcceptanceError('A retest needs a reviewable reason.')
    output = _private_directory(output, 'Retest output')
    output.mkdir(parents=True, exist_ok=False)
    revision = 2
    match = re.search(r'\.r([0-9]+)-[0-9a-f]{4}$', case['id'])
    if match:
        revision = int(match.group(1)) + 1
    entry = next(e for e in CATALOG if e['base'] == case['base'])
    peer_dir = output / 'peer-configs'
    peer_dir.mkdir()
    used = set(plan['context'].get('usedIds', []))
    for other in plan['cases']:
        used.update((other.get('recipe') or {}).get('ids', []))
    fresh = build_case(entry, plan['context'], plan['products'], plan['missing'], used, peer_dir,
                       suffix=f'.r{revision}-{secrets.token_hex(2)}')
    new = dict(plan, createdUtc=utc(), parentPlanSha256=plan_sha,
               retestOf={'caseId': case_id, 'reason': reason.strip()}, cases=[fresh],
               maximumApplicationSends=fresh.get('sendLimit') or 0)
    # A retest reuses no data directory or test identifier from its parent.
    write_plan(output, new)
    return output / 'plan.json'


# Authorization, registry and gates ---------------------------------------------------

def load_authorization(path, plan_sha, case_id, now):
    auth, raw = read_json(path)
    _require_keys(auth, 'authorization', ('format', 'formatVersion', 'planSha256', 'grantedBy', 'grantedUtc',
                                          'window', 'cases', 'maxApplicationSends', 'inbox',
                                          'replacementAllowed', 'faults', 'notes'))
    if auth['format'] != AUTHORIZATION_FORMAT or auth['formatVersion'] != FORMAT_VERSION:
        raise AcceptanceError('Not a version 1 authorization file.')
    if auth['planSha256'] != plan_sha:
        raise AcceptanceError('The authorization names a different plan.')
    if case_id not in auth['cases']:
        raise AcceptanceError('The authorization does not cover this case.')
    window = _require_keys(auth['window'], 'authorization.window', ('notBeforeUtc', 'notAfterUtc'))
    if not parse_utc(window['notBeforeUtc'], 'notBeforeUtc') <= now <= parse_utc(window['notAfterUtc'], 'notAfterUtc'):
        raise AcceptanceError('The current time is outside the authorized window.')
    if not _int(auth['maxApplicationSends'], 0, 100000):
        raise AcceptanceError('maxApplicationSends must be explicit.')
    inbox = _require_keys(auth['inbox'], 'authorization.inbox',
                          ('productMaxEntriesPerInvocation', 'productConsumptionConsented',
                           'counterpartConsumptionConsented'))
    if not _int(inbox['productMaxEntriesPerInvocation'], 0, 4096):
        raise AcceptanceError('Inbox consumption limit must be explicit.')
    if auth['replacementAllowed'] is not False and auth['replacementAllowed'] is not True:
        raise AcceptanceError('replacementAllowed must be a boolean.')
    if not isinstance(auth['faults'], list) or any(
            not isinstance(boundary, str) or boundary not in FAULT_BOUNDARIES for boundary in auth['faults']):
        raise AcceptanceError('Authorization faults must list recognized fault boundaries.')
    return auth, sha256(raw)


def read_registry(root):
    path = Path(root) / 'registry.jsonl'
    if not path.exists():
        return []
    entries = []
    for number, line in enumerate(path.read_text().splitlines(), 1):
        entry = json.loads(line)
        if not isinstance(entry, dict) or entry.get('event') not in ('started', 'finished', 'ingested', 'resolved'):
            raise AcceptanceError(f'Invalid registry entry on line {number}.')
        entries.append(entry)
    return entries


def append_registry(root, entry):
    path = Path(root) / 'registry.jsonl'
    with path.open('a') as stream:
        stream.write(json.dumps(entry, sort_keys=True) + '\n')
        stream.flush()
        os.fsync(stream.fileno())


@contextmanager
def _lock_evidence(root):
    """Keep the same lock inode for every writer to this evidence root."""
    root.mkdir(parents=True, exist_ok=True)
    with (root / '.registry.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as error:
            raise AcceptanceError('Another operation owns this evidence root.') from error
        yield


def _invocation_id():
    return datetime.datetime.now(datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ') + '-' + secrets.token_hex(4)


def start_gate(case, state, now, plan=None):
    """Return the start boundary for a case about to execute, or raise."""
    boundary, reasons = gate(case, now, state, plan=plan)
    if reasons:
        raise AcceptanceError('; '.join(reasons))
    return boundary


def _ended_by(value, started):
    return value is not None and parse_utc(value, 'endedUtc') <= started


def _ownership_contaminated(verdict):
    return verdict['verdict'] == 'UNCONFIRMED' and verdict['claims'].get('ownershipContamination') is True


def gate(case, started, state, *, invocation=None, plan=None):
    """Evaluate every start precondition of a case at time `started`.

    Returns (boundary, reasons). The same rule applies before execution, to App
    receipts afterward, and when re-checking CLI verdicts against later evidence.
    """
    reasons = []
    verdicts = state['verdicts']
    for dependency in case['dependsOn']:
        product = {'C1-info': 'cli', 'A1-app-check': 'app'}.get(dependency)
        if not any(v['base'] == dependency and v['verdict'] == 'PASS' and _ended_by(v.get('endedUtc'), started)
                   and (not product or plan is None or _same_product(
                       product, plan['products'], state['plans'][key.split(':', 1)[0]]['products']))
                   for key, v in verdicts.items()):
            reasons.append(f'Dependency {dependency} has no PASS verdict that ended before this case started.')
    if not case['touchesCompanion']:
        return 'not-required', reasons
    exclusive = [r for r in state['receipts'] if r['receipt']['kind'] == 'exclusive-start'
                 and r.get('verdict') == 'PASS' and _ended_by(r['receipt']['endedUtc'], started)]
    covering = [r for r in exclusive if parse_utc(r['receipt']['body']['window']['notBeforeUtc'], 'window')
                <= started <= parse_utc(r['receipt']['body']['window']['notAfterUtc'], 'window')]
    if not covering:
        reasons.append('No passing exclusive-start receipt (G1) covers this start time.')
        return None, reasons
    previous = latest_companion_work(state['timeline'], started, invocation)
    if previous is None:
        return 'exclusive-start', reasons
    if previous.get('appReceiptPending'):
        reasons.append(f"{previous['caseId']} has an outstanding App receipt; register it before starting {case['id']}.")
        return None, reasons
    idle = parse_utc(covering[-1]['receipt']['body']['serverIdle']['observedUtc'], 'observedUtc')
    if previous['endedUtc'] is not None and parse_utc(previous['endedUtc'], 'endedUtc') <= idle <= started:
        return 'exclusive-start', reasons
    for item in state['receipts']:
        body = item['receipt']['body']
        if (item['receipt']['kind'] == 'quiescence' and item.get('verdict') == 'PASS'
                and body['beforeCase'] == case['id'] and previous['endedUtc'] is not None
                and parse_utc(previous['endedUtc'], 'endedUtc')
                <= parse_utc(body['remoteQuiescence']['observedUtc'], 'observedUtc') <= started):
            return 'quiescence-receipt', reasons
    sequential_evidence = [v for v in verdicts.values() if v['base'] == 'O3-check-then-diagnostic'
                           and _ended_by(v.get('endedUtc'), started)]
    sequential = (any(v['verdict'] == 'PASS' for v in sequential_evidence)
                  and not any(_ownership_contaminated(v) for v in sequential_evidence))
    if (sequential and _ended_by(previous['endedUtc'], started) and previous['settled']
            and previous['unresolvedRemoteWork'] is False):
        return 'qualified-sequential', reasons
    reasons.append(f"{previous['caseId']} left remote disposition unestablished; ingest an independent "
                   f"quiescence receipt for {case['id']} observed between that work and this start, "
                   f"or qualify O3 and settle the previous work.")
    return None, reasons


def latest_companion_work(timeline, before, exclude=None):
    """The latest Companion-touching work started before `before`; open work counts as latest."""
    items = [t for t in timeline if t['identity'] != exclude
             and (before is None or t['startedUtc'] is None
                  or parse_utc(t['startedUtc'], 'startedUtc') <= before)]
    if not items:
        return None
    open_items = [t for t in items if t['endedUtc'] is None]
    if open_items:
        return open_items[-1]
    return max(items, key=lambda t: parse_utc(t['endedUtc'], 'endedUtc'))


# Process execution ------------------------------------------------------------------

class StartFailed(Exception):
    pass


class Proc:
    def __init__(self, folder, invocation, env):
        self.invocation = invocation
        self.label = invocation['label']
        self.stdout = folder / f'{self.label}.stdout.txt'
        self.stderr = folder / f'{self.label}.stderr.txt'
        self.meta = folder / f'{self.label}.process.json'
        self.started = utc()
        self.forced = False
        self.watchdog = invocation['watchdogSeconds']
        self._write({'startedUtc': self.started, 'pid': None})
        with self.stdout.open('xb') as out, self.stderr.open('xb') as err:
            # Files drain both streams while the child runs. A new session keeps a
            # terminal SIGINT aimed at the executor away from finite children.
            try:
                self.process = subprocess.Popen(invocation['argv'], stdout=out, stderr=err,
                                                stdin=subprocess.DEVNULL, env=env, start_new_session=True)
            except OSError as error:
                _not_started(folder, invocation, f'start failed: {type(error).__name__}')
                raise StartFailed from error
        self.deadline = time.monotonic() + self.watchdog
        self._write({'startedUtc': self.started, 'pid': self.process.pid})

    def _write(self, extra):
        record = {'label': self.label, 'role': self.invocation['role'], 'operation': self.invocation['operation'],
                  'tool': self.invocation['tool'], 'argv': self.invocation['argv'],
                  'expectedExit': self.invocation['expectedExit'], 'watchdogSeconds': self.watchdog, **extra}
        self.meta.write_text(json.dumps(record, indent=2) + '\n')

    def alive(self):
        return self.process.poll() is None

    def text(self):
        return self.stdout.read_text(errors='replace'), self.stderr.read_text(errors='replace')

    def wait(self):
        while self.alive() and time.monotonic() < self.deadline:
            time.sleep(0.05)
        if self.alive():
            # Abnormal reclaim of an owned test process. Never a normal Cancel or Quit.
            self.forced = True
            try:
                os.killpg(self.process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            try:
                self.process.wait(timeout=30)
            except subprocess.TimeoutExpired:
                pass
        self._write({'startedUtc': self.started, 'pid': self.process.pid, 'endedUtc': utc(),
                     'actualExit': self.process.poll(), 'forcedTermination': self.forced})
        return self


def _not_started(folder, invocation, reason):
    (folder / f"{invocation['label']}.process.json").write_text(json.dumps({
        'label': invocation['label'], 'role': invocation['role'], 'operation': invocation['operation'],
        'tool': invocation['tool'], 'argv': invocation['argv'], 'expectedExit': invocation['expectedExit'],
        'notStarted': reason}, indent=2) + '\n')


def _receiver_ready(proc, guard, initialization):
    """Observable peer readiness, or a declared scheduling guard that proves nothing."""
    if proc.invocation['tool'] == 'openhop-peer':
        name = 'peer_reception_active' if proc.invocation['operation'] == 'listen' else 'peer_session_ready'
        deadline = time.monotonic() + initialization + guard
        while time.monotonic() < deadline and proc.alive():
            records, _ = json_lines(proc.text()[0])
            if any(r.get('event') == name for r in records):
                return {'observed': name}
            time.sleep(0.05)
        return None
    deadline = time.monotonic() + guard
    while time.monotonic() < deadline:
        if not proc.alive() or 'Error:' in proc.text()[1]:
            return None
        time.sleep(0.05)
    return {'observed': None, 'schedulingGuardSeconds': guard, 'meaning': 'not readiness'}


def run_case(case, folder, env, context, interrupt):
    invocations = {i['label']: i for i in case['invocations']}
    procs, notes = [], {}

    def start(label):
        if interrupt['requested']:
            _not_started(folder, invocations[label], 'interrupted before start')
            return None
        try:
            proc = Proc(folder, invocations[label], env)
        except StartFailed:
            return None
        procs.append(proc)
        return proc

    flow = case.get('flow') or 'receiver-first'
    guard = context['coordination']['receiverGuardSeconds']
    init = context['budgets']['initializationSeconds']
    try:
        if 'X' not in invocations:
            proc = start('P')
            if proc:
                if case['base'] == 'C12-fault':
                    while proc.alive() and time.monotonic() < proc.deadline and not interrupt['requested']:
                        records, _ = json_lines(proc.text()[0])
                        events = {record.get('event') for record in records}
                        if 'ready' in events and not events & {'end', 'failure'}:
                            (folder / 'watch-ready.json').write_text(json.dumps({'observedUtc': utc()}) + '\n')
                            print('Watch is ready. Apply only the authorized fault now.', file=sys.stderr, flush=True)
                            break
                        time.sleep(0.05)
                proc.wait()
        else:
            product_receives = invocations['P']['operation'] in ('listen', 'respond') if 'P' in invocations else False
            receiver, initiator = ('P', 'X') if product_receives else ('X', 'P')
            if 'P' not in invocations:
                receiver, initiator = 'X', None
            first = start(receiver)
            if first and initiator is None:
                print(f'Counterpart started (pid {first.process.pid}); run the App case now.', file=sys.stderr,
                      flush=True)
            ready = _receiver_ready(first, guard, init) if first and initiator else None
            notes['receiverReadiness'] = ready
            second = None
            if initiator is not None:
                if ready is None:
                    _not_started(folder, invocations[initiator], 'receiver exited, failed or showed no readiness')
                else:
                    if (invocations[initiator]['operation'] == 'send' and
                            first.invocation['tool'] == 'meshctl' and first.invocation['operation'] == 'listen'):
                        records, _ = json_lines(first.text()[0])
                        notes['datagramsBeforeSend'] = len(_listen_datagrams(records))
                    second = start(initiator)
            if second:
                second.wait()
            if flow == 'cancel-after-pong' and second is not None and first.alive():
                pong = evaluate_ping(invocation_facts(_record(second), context), exact=True)
                if pong:
                    # Scheduling only: a Fabric with several egress radios can deliver
                    # the PONG before the responder's OK. The verdict still requires a
                    # confirmed response with nothing pending at cancellation.
                    deadline = time.monotonic() + CANCEL_SETTLE_SECONDS
                    while time.monotonic() < deadline and first.alive() and not interrupt['requested']:
                        time.sleep(0.05)
                    notes['cancelSettleSeconds'] = CANCEL_SETTLE_SECONDS
                if not pong:
                    notes['signal'] = {'sent': False, 'reason': 'counterpart exact PONG not confirmed'}
                elif interrupt['requested']:
                    notes['signal'] = {'sent': False, 'reason': 'executor interrupted'}
                else:
                    (folder / 'signal-precondition.json').write_text(json.dumps({
                        'signalUtc': utc(), 'counterpartExactPongAndCleanup': True,
                        'productStillActive': True, 'productPid': first.process.pid}, indent=2) + '\n')
                    try:
                        os.kill(first.process.pid, signal.SIGINT)
                        notes['signal'] = {'sent': True, 'signal': 'SIGINT'}
                    except ProcessLookupError:
                        notes['signal'] = {'sent': False, 'reason': 'product already exited'}
            if first:
                first.wait()
        for label in ('H1', 'H2'):
            if label in invocations:
                product = next((p for p in procs if p.label == 'P'), None)
                if product is None or product.process.returncode is None:
                    _not_started(folder, invocations[label], 'product did not settle')
                    continue
                proc = start(label)
                if proc:
                    proc.wait()
    finally:
        for proc in procs:
            if proc.alive():
                proc.wait()
    return notes


def _record(proc):
    stdout, stderr = proc.text()
    return {**proc.invocation, 'actualExit': proc.process.returncode, 'forcedTermination': proc.forced,
            'stdout': stdout, 'stderr': stderr, 'startedUtc': proc.started}


def execute(plan_path, case_id, evidence, authorization_path, role=None):
    plan, plan_sha = load_plan(plan_path)
    validate_plan(plan)
    case = next((c for c in plan['cases'] if c['id'] == case_id), None)
    if case is None or not case['ready']:
        raise AcceptanceError('The case is unknown or blocked by missing inputs.')
    if case['kind'] == 'app':
        if role != 'counterpart' or not case.get('invocations'):
            raise AcceptanceError('App cases run in the GUI; only their counterpart runs here.')
    elif case['kind'] != 'cli':
        raise AcceptanceError('Receipt cases are ingested, not executed.')
    root = _evidence_root(plan, evidence)
    # Hold the lock through settlement, so every executor sees the previous
    # reservation or result before it checks authorization or starts a child.
    with _lock_evidence(root):
        return _execute_case(plan_path, plan, plan_sha, case, root, authorization_path)


def _execute_case(plan_path, plan, plan_sha, case, root, authorization_path):
    case_id = case['id']
    now = datetime.datetime.now(datetime.timezone.utc)
    auth, auth_sha = load_authorization(authorization_path, plan_sha, case_id, now)
    registry = read_registry(root)
    if any(e['event'] == 'started' and e['planSha256'] == plan_sha and e['caseId'] == case_id for e in registry):
        raise AcceptanceError('This case already has an invocation; use retest for a new one.')
    state = evaluate_evidence(root, extra_plans=[(plan, plan_sha)])
    if state['problems']:
        raise AcceptanceError('Reconcile evidence integrity first: ' + '; '.join(state['problems']))
    # An App counterpart runs just before the GUI attempt, which then touches the Companion.
    boundary = start_gate(case, state, now, plan)
    used = sum(item['sendUpperBound'] for item in state['invocations'] if item['planSha256'] == plan_sha)
    if used + case['sendLimit'] > auth['maxApplicationSends']:
        raise AcceptanceError('The authorized send ceiling cannot cover this case.')
    for invocation in case['invocations']:
        if invocation['role'] == 'product' and invocation['inboxLimit'] > auth['inbox']['productMaxEntriesPerInvocation']:
            raise AcceptanceError('Product inbox consumption exceeds the authorization.')
        if invocation['inboxLimit'] and invocation['role'] == 'product' and auth['inbox']['productConsumptionConsented'] is not True:
            raise AcceptanceError('Product inbox consumption is not consented.')
        if invocation['role'] == 'counterpart' and invocation['inboxLimit'] and \
                auth['inbox']['counterpartConsumptionConsented'] is not True:
            raise AcceptanceError('Counterpart inbox consumption is not consented.')
    approved_faults = []
    if case['base'] == 'C12-fault':
        approved_faults = [f for f in plan['context']['faults'] if f['boundary'] in auth['faults']]
        if not approved_faults:
            raise AcceptanceError('The authorization lists no fault boundary from this plan.')
    target = plan['context']['target']
    if target['addressPolicy'] == 'single-address-verified':
        address = target.get('resolvedAddress')
        machine = socket.gethostname()
        latest = next((e for e in reversed(registry) if e['event'] == 'resolved'
                       and e['planSha256'] == plan_sha and e['executionHost'] == machine), None)
        if not address or latest is None or latest.get('address') != address or latest['singleAddress'] is not True:
            raise AcceptanceError('Resolve the name to the reviewed single address from this host first.')
    _verify_products(plan, case)
    for invocation in case['invocations']:
        for argument in invocation['argv']:
            if argument.startswith('--data-dir=') and Path(argument.split('=', 1)[1]).exists():
                raise AcceptanceError('The case data directory already exists.')
    invocation_id = _invocation_id()
    folder = root / case_id / invocation_id
    folder.mkdir(parents=True)
    (folder / 'execution.json').write_text(json.dumps({
        'planPath': str(Path(plan_path).resolve()), 'planSha256': plan_sha, 'caseId': case_id,
        'authorizationSha256': auth_sha, 'startBoundary': boundary, 'createdUtc': utc(),
        'executionHost': socket.gethostname(), 'python': sys.executable, 'pythonVersion': sys.version.split()[0],
        'productInventorySha256': (plan['products'].get('cli') or {}).get('inventorySha256')}, indent=2) + '\n')
    append_registry(root, {'event': 'started', 'planSha256': plan_sha, 'planPath': str(Path(plan_path).resolve()),
                           'caseId': case_id, 'invocationId': invocation_id, 'utc': utc(),
                           'startBoundary': boundary, 'sendLimit': case['sendLimit'],
                           **({'approvedFaults': approved_faults} if approved_faults else {})})
    env = dict(os.environ, PATH='/opt/homebrew/share/flutter/bin:/usr/bin:' + os.environ.get('PATH', ''))
    interrupt = {'requested': False}
    # Termination requests are deferred: no new process starts, and already
    # started finite children are settled or reclaimed before the executor exits.
    handled = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
    previous = {s: signal.signal(s, lambda *_: interrupt.__setitem__('requested', True)) for s in handled}
    try:
        for invocation in case['invocations']:
            if invocation['tool'] == 'meshctl':
                for argument in invocation['argv']:
                    if argument.startswith('--data-dir='):
                        Path(argument.split('=', 1)[1]).parent.mkdir(parents=True, exist_ok=True)
        notes = run_case(case, folder, env, plan['context'], interrupt)
    finally:
        for number, handler in previous.items():
            signal.signal(number, handler)
    integrity = 'verified'
    try:
        _verify_products(plan, case)
    except AcceptanceError:
        integrity = 'changed'
    (folder / 'notes.json').write_text(json.dumps({**notes, 'postRunProductIntegrity': integrity,
                                                    'interrupted': interrupt['requested']}, indent=2) + '\n')
    append_registry(root, {'event': 'finished', 'planSha256': plan_sha, 'caseId': case_id,
                           'invocationId': invocation_id, 'utc': utc()})
    state = evaluate_evidence(root, extra_plans=[(plan, plan_sha)])
    verdict = state['verdicts'][f'{plan_sha}:{case_id}' + ('#counterpart' if case['kind'] == 'app' else '')]
    print(json.dumps({'caseId': case_id, 'invocationId': invocation_id, 'verdict': verdict['verdict'],
                      'reasons': verdict['reasons']}))
    return 0 if verdict['verdict'] == 'PASS' else 1


def _verify_products(plan, case):
    cli = plan['products'].get('cli')
    if any(i['tool'] == 'meshctl' for i in case['invocations']):
        if cli is None or inventory(cli['bundle']) != cli['inventory']:
            raise AcceptanceError('CLI bundle bytes or file set changed since planning.')
    if any(i['tool'] == 'openhop-peer' for i in case['invocations']):
        if peer_source_hashes() != plan['products']['peer']['sources']:
            raise AcceptanceError('Development peer sources changed since planning.')
        for invocation in case['invocations']:
            if invocation['tool'] == 'openhop-peer':
                _peer_arguments(invocation)


# Network preflight -------------------------------------------------------------------

def resolve(plan_path, evidence):
    plan, plan_sha = load_plan(plan_path)
    target = plan['context']['target']
    if target['addressPolicy'] != 'single-address-verified' or target['host'] is None:
        raise AcceptanceError('Only a DNS target with the single-address policy needs this preflight.')
    root = _evidence_root(plan, evidence)
    address = target.get('resolvedAddress')
    if not address:
        raise AcceptanceError('The DNS plan needs a reviewed resolvedAddress.')
    with _lock_evidence(root):
        # Record failed lookups too. Execution must see the latest attempt
        # before it can connect to the pinned address.
        try:
            infos = socket.getaddrinfo(target['host'], target['port'], type=socket.SOCK_STREAM)
        except OSError:
            infos = ()
        addresses = sorted({str(ipaddress.ip_address(info[4][0])) for info in infos})
        entry = {'event': 'resolved', 'planSha256': plan_sha, 'utc': utc(), 'executionHost': socket.gethostname(),
                 'addressCount': len(addresses), 'singleAddress': len(addresses) == 1,
                 'address': address if addresses == [address] else None}
        (root / f"resolve-{entry['utc'].replace(':', '')}.json").write_text(
            json.dumps({**entry, 'addresses': addresses}, indent=2) + '\n')
        append_registry(root, entry)
    if entry['address'] is None:
        raise AcceptanceError('DNS did not resolve solely to the reviewed address.')
    return entry


# Output parsing and facts --------------------------------------------------------------

def json_lines(text):
    records, bad = [], 0
    for line in HOOK_BANNER.sub('', text).splitlines():
        if not line.strip():
            continue
        try:
            value = json.loads(line)
        except json.JSONDecodeError:
            bad += 1
            continue
        if isinstance(value, dict):
            records.append(value)
        else:
            bad += 1
    return records, bad


_ENDPOINT_KEYS = {'connection', 'host', 'tcpHost', 'tcpPort', 'target', 'portPath'}


def _leaks(value, host):
    if isinstance(value, dict):
        return bool(_ENDPOINT_KEYS & set(value)) or any(_leaks(v, host) for v in value.values())
    if isinstance(value, list):
        return any(_leaks(v, host) for v in value)
    return isinstance(value, str) and _mentions_host(value, host)


def _mentions_host(text, host):
    if ip_literal(host) is not None:
        return host in text
    name = re.escape(host.rstrip('.'))
    return re.search(rf'(?<![A-Za-z0-9_.-]){name}(?![A-Za-z0-9_-]|\.[A-Za-z0-9_-])',
                     text, re.IGNORECASE) is not None


def _send_facts(result, key='send'):
    send = (result or {}).get(key)
    return send if isinstance(send, dict) else None


def _accepted(send):
    return bool(send) and all(send.get(k) is True for k in
                              ('localWriteCompleted', 'localOkObserved', 'deviceAcceptanceConfirmed'))


def _send_unresolved(send, rejected=False):
    """True when a dispatched send has no associated OK or ERR; an associated ERR settles it."""
    if send is None:
        return None
    if send.get('pendingAtTermination') is True:
        return True
    settled = (send.get('localOkObserved') is True or rejected
               or (send.get('commandFailure') or {}).get('matchingResponseObserved') is True)
    return send.get('dispatched') is True and not settled


def _session_failure(stderr):
    found = re.findall(r'Error: Session failure: (\{[^\n]*\})', stderr)
    if len(found) != 1:
        return None
    try:
        value = json.loads(found[0])
    except json.JSONDecodeError:
        return None
    return value if isinstance(value, dict) else None


def _failure_unresolved(failure):
    if failure is None:
        return None
    if failure.get('stage') == 'opening' and failure.get('commandOpcode') is None:
        return False
    if failure.get('kind') == 'deviceRejected':
        return False
    return True


def invocation_facts(record, context):
    """Interpret one invocation against the current product output contracts."""
    target = context['target']
    hosts = (host for host in (target['host'], target.get('resolvedAddress')) if host)
    operation = record['operation']
    facts = {'label': record['label'], 'role': record['role'], 'operation': operation,
             'exit': record.get('actualExit'), 'expectedExit': record['expectedExit'], 'problems': [],
             'cleanup': None, 'sends': None, 'unresolvedRemoteWork': None, 'final': None, 'records': [],
             'forced': bool(record.get('forcedTermination')), 'notStarted': record.get('notStarted')}
    if facts['notStarted']:
        facts['sends'] = 0
        facts['unresolvedRemoteWork'] = False
        return facts
    if facts['forced']:
        facts['problems'].append('abnormal watchdog reclaim; release unconfirmed')
    if facts['exit'] is None:
        facts['problems'].append('process did not settle')
    stdout, stderr = record.get('stdout', ''), record.get('stderr', '')
    records, bad = json_lines(stdout)
    facts['records'] = records
    if bad:
        facts['problems'].append('unparseable or partial stdout')
    if record['tool'] == 'openhop-peer':
        _peer_facts(facts, records)
    elif operation == 'info':
        _info_facts(facts, records, stdout, stderr, context)
    elif operation == 'watch':
        _watch_facts(facts, records, stderr, context)
    elif operation in ('history-list', 'history-export'):
        _history_facts(facts, records, stderr)
    else:
        _datagram_facts(facts, records, record.get('recorded', False))
    if record['tool'] == 'meshctl':
        visible = [r for r in records if not (operation in ('info', 'watch') and
                                              (r.get('command') == 'info' or r.get('event') == 'ready'))]
        if any(_leaks(visible, host) or (record['role'] == 'product' and _mentions_host(stderr, host))
               for host in hosts):
            facts['problems'].append('endpoint appears outside the permitted Info/Watch ready projection')
    return facts


def _peer_facts(facts, records):
    peers = [r for r in records if r.get('tool') == 'openhop_peer']
    if len(peers) != len(records):
        facts['problems'].append('unknown peer output schema')
    ends = [r for r in peers if r.get('event') == 'end']
    if len(ends) != 1:
        facts['problems'].append('peer lacks exactly one end record')
        return
    end = ends[0]
    facts['final'] = end
    facts['cleanup'] = (end.get('cleanup') or {}).get('state')
    if end.get('exitCode') != facts['exit']:
        facts['problems'].append('peer end exit differs from the process exit')
    _counts(facts, facts['operation'], end.get('result'), end.get('failure'))


def _info_facts(facts, records, stdout, stderr, context):
    if facts['exit'] == 0:
        if len(records) != 1:
            facts['problems'].append('Info success needs one JSON object')
            return
        info = records[0]
        expected = {'kind': 'tcp', 'host': _connection_host(context['target']), 'port': context['target']['port']}
        if (info.get('schemaVersion') != 1 or info.get('command') != 'info' or 'port' in info
                or info.get('connection') != expected or info.get('initializationCompleted') is not True
                or info.get('sessionClosed') is not True or info.get('appTargetVersion') != 3
                or not isinstance(info.get('device'), dict) or not isinstance(info.get('self'), dict)):
            facts['problems'].append('Info does not match the TCP version 1 projection')
            return
        facts.update(final=info, cleanup='succeeded', sends=0, unresolvedRemoteWork=False)
    else:
        if stdout.strip():
            facts['problems'].append('failed Info must leave stdout empty')
        failure = _session_failure(stderr)
        facts['final'] = {'sessionFailure': failure}
        facts['sends'] = 0
        facts['unresolvedRemoteWork'] = _failure_unresolved(failure)


def _watch_facts(facts, records, stderr, context):
    if any(r.get('schemaVersion') != 1 or r.get('command') != 'watch' for r in records):
        facts['problems'].append('unknown Watch output schema')
    known = {'state', 'ready', 'unassociated_response', 'failure', 'end'}
    if any(r.get('event') not in known for r in records):
        facts['problems'].append('unknown Watch event')
    ready = [r for r in records if r.get('event') == 'ready']
    ends = [r for r in records if r.get('event') == 'end']
    facts['sends'] = 0
    if len(ends) != 1 or records[-1:] != ends:
        facts['problems'].append('Watch needs exactly one final end record')
        return
    end = ends[0]
    facts['final'] = end
    facts['cleanup'] = end.get('cleanup')
    if end.get('exitCode') != facts['exit']:
        facts['problems'].append('Watch end exit differs from the process exit')
    if len(ready) > 1:
        facts['problems'].append('Watch printed more than one ready record')
    if ready:
        expected = {'kind': 'tcp', 'host': _connection_host(context['target']), 'port': context['target']['port']}
        if ready[0].get('connection') != expected or ready[0].get('sessionClosed') is not False:
            facts['problems'].append('Watch ready does not match the TCP projection')
    failures = [r for r in records if r.get('event') == 'failure']
    facts['watchReady'] = bool(ready)
    facts['watchFailure'] = failures[0] if failures else None
    facts['unassociatedOpcodes'] = [r.get('opcode') for r in records if r.get('event') == 'unassociated_response']
    if end.get('reason') == 'duration':
        facts['unresolvedRemoteWork'] = False
    elif failures:
        facts['unresolvedRemoteWork'] = _failure_unresolved(failures[0])


def _datagram_facts(facts, records, recorded):
    operation = facts['operation']
    if any(r.get('schemaVersion') != 1 or r.get('command') != 'datagram' or r.get('operation') != operation
           for r in records):
        facts['problems'].append('unknown datagram output schema')
        return
    if operation == 'listen' and not recorded:
        if any(r.get('event') not in ('datagram', 'failure', 'end') for r in records):
            facts['problems'].append('unknown listen event')
        ends = [r for r in records if r.get('event') == 'end']
        if len(ends) != 1 or records[-1:] != ends:
            facts['problems'].append('listen needs exactly one final end record')
            return
        final = ends[0]
        facts['datagrams'] = _listen_datagrams(records)
    else:
        if len(records) != 1:
            facts['problems'].append('datagram needs exactly one final object')
            return
        final = records[0]
    facts['final'] = final
    if final.get('exitCode') != facts['exit']:
        facts['problems'].append('final exitCode differs from the process exit')
    cleanup = final.get('cleanup') or {}
    if recorded:
        recording = final.get('recording') or {}
        ok = (recording.get('fullySuccessful') is True and isinstance(recording.get('runId'), str)
              and all((recording.get(p) or {}).get('state') == 'committed' for p in ('registration', 'logical', 'cleanup'))
              and cleanup.get('aggregate') == 'succeeded'
              and (final.get('signalCleanup') or {}).get('state') == 'succeeded'
              and (final.get('storageClose') or {}).get('state') == 'closed')
        facts['cleanup'] = 'succeeded' if ok else 'failed'
        facts['runId'] = recording.get('runId')
    else:
        facts['cleanup'] = cleanup.get('state')
    _counts(facts, operation, final.get('result'), final.get('failure'))


def _counts(facts, operation, result, failure):
    """Known application sends, and whether dispatched remote work lacks a settled reply.

    A missing fact is unknown: the send ceiling stays reserved and the next
    conflicting case needs independent quiescence evidence.
    """
    session = (failure or {}).get('session') or {}
    early = (not result and session.get('stage') in ('opening', 'initializing')
             and session.get('commandOpcode') in (None, 0x16, 0x01))
    reception = (result or {}).get('reception')
    reads = None if not isinstance(reception, dict) else reception.get('dispatchedReads') != reception.get('completedReads')
    signals = []
    if operation == 'listen':
        facts['sends'] = 0
        signals.append(reads)
    elif operation in ('send', 'ping'):
        send = _send_facts(result)
        if send is not None and type(send.get('attempted')) is bool:
            facts['sends'] = int(send['attempted'])
        elif early:
            facts['sends'] = 0
        rejected = session.get('kind') == 'deviceRejected' and session.get('commandOpcode') == 0x3E
        signals.append(_send_unresolved(send, rejected) if send is not None else
                       (_failure_unresolved(session) if early else None))
        if operation == 'ping' and not early:
            signals.append(reads)
    elif operation == 'respond':
        attempts = (result or {}).get('responseAttempts')
        if type(attempts) is int:
            facts['sends'] = attempts
            last = _send_facts(result, 'lastSend')
            signals.append(False if last is None and attempts == 0 else _send_unresolved(last))
            signals.append(attempts != result.get('localResponsesConfirmed'))
            signals.append(reads)
        elif early:
            facts['sends'] = 0
            signals.append(_failure_unresolved(session))
        else:
            signals.append(None)
    facts['unresolvedRemoteWork'] = True if True in signals else None if None in signals else False


def _history_facts(facts, records, stderr):
    facts['sends'] = 0
    facts['unresolvedRemoteWork'] = False
    if len(records) != 1:
        facts['problems'].append('History output needs one JSON object')
        return
    value = records[0]
    facts['final'] = value
    if facts['operation'] == 'history-list':
        if value.get('schemaVersion') != 1 or value.get('exitCode') != 0 or \
                (value.get('storageClose') or {}).get('state') != 'closed' or not isinstance(value.get('items'), list):
            facts['problems'].append('History list lacks schema 1, success or actual close')
        facts['cleanup'] = (value.get('storageClose') or {}).get('state') == 'closed' and 'succeeded' or 'failed'
        facts['historyRuns'] = value.get('items') or []
    else:
        meta = [r for r in json_lines(stderr)[0] if r.get('event') == 'metadata']
        if set(value) != {'diagnosticSummaryFormatVersion', 'exportedAt', 'runs'} or \
                value.get('diagnosticSummaryFormatVersion') != 1 or len(meta) != 1 or \
                (meta[0].get('storageClose') or {}).get('state') != 'closed':
            facts['problems'].append('Safe export lacks version 1 or closed-storage metadata')
        facts['cleanup'] = 'succeeded' if meta and (meta[0].get('storageClose') or {}).get('state') == 'closed' else 'failed'
        facts['historyRuns'] = value.get('runs') or []


def evaluate_ping(facts, exact=True):
    result = (facts.get('final') or {}).get('result') or {}
    return (facts['exit'] == 0 and facts['cleanup'] == 'succeeded' and not facts['problems']
            and result.get('roundTripSucceeded') is True and result.get('matchingPongObserved') is True
            and result.get('exactContentValidated') is True and type(result.get('applicationRttUs')) is int
            and _accepted(_send_facts(result)))


def _responder(facts, attempts):
    result = (facts.get('final') or {}).get('result') or {}
    return (result.get('responseAttempts') == attempts and result.get('localResponsesConfirmed') == attempts
            and _accepted(_send_facts(result, 'lastSend')))


def _clean(facts, exit_code=0):
    return facts['exit'] == exit_code and facts['cleanup'] == 'succeeded' and not facts['problems']


def reception_inference(facts):
    """Structural inference from MeshCoreReception: reads are demand driven, never polled."""
    final = facts.get('final') or {}
    result = final.get('result') or {}
    reception = result.get('reception')
    if not isinstance(reception, dict) or facts['exit'] not in (0, 130) or reception.get('reason') == 'entryLimit':
        return {}
    published, completed = reception.get('publishedEntries'), reception.get('completedReads')
    if type(published) is not int or type(completed) is not int:
        return {}
    if completed < published + 2:
        return {}
    # A terminal read can settle without publishing. At least one earlier
    # excess read still returned empty, so demand for the next one needed a notice.
    return {'0x0A-empty': 'a completed read returned NO_MORE_MESSAGES',
            '0x83': 'a read after an empty result required a MSG_WAITING notice'}


def evaluate_cli_case(case, facts_by_label, context):
    """Return verdict, reasons and the narrow claims this case can support."""
    reasons, claims = [], {}
    all_facts = list(facts_by_label.values())
    for facts in all_facts:
        if facts['notStarted']:
            reasons.append(f"{facts['label']} not started: {facts['notStarted']}")
        reasons += [f"{facts['label']}: {p}" for p in facts['problems']]
    if any(f['exit'] is None or f['forced'] for f in all_facts if not f['notStarted']):
        return 'BLOCKED', reasons, claims
    for invocation in case['invocations']:
        facts = facts_by_label.get(invocation['label'])
        if facts is None:
            reasons.append(f"{invocation['label']} has no retained process record")
            return 'BLOCKED', reasons, claims
        if not facts['notStarted'] and facts['exit'] != invocation['expectedExit']:
            reasons.append(f"{invocation['label']} exited {facts['exit']}, expected {invocation['expectedExit']}")
        if facts['sends'] is not None and facts['sends'] > invocation['sendLimit']:
            reasons.append(f"{invocation['label']} exceeded its send limit")
    if reasons:
        return 'FAIL', reasons, claims
    p, x = facts_by_label.get('P'), facts_by_label.get('X')
    base = case['base']
    recipe = case.get('recipe') or {}
    content_bytes = (recipe.get('content') or {}).get('bytes')
    ok = False
    if base == 'C1-info':
        ok = _clean(p)
        claims = {'binaryInitialization': ok, 'binaryStream': ok}
    elif base == 'C2-watch':
        ok = _clean(p) and p.get('watchReady') and p['final'].get('reason') == 'duration'
        claims = {'watchReady': ok, 'opcodesObserved': p.get('unassociatedOpcodes', [])}
        if 0x83 in p.get('unassociatedOpcodes', []):
            claims['0x83'] = 'Watch observed an unassociated MSG_WAITING notice'
    elif base == 'C3-send':
        accepted = _clean(p) and _accepted(_send_facts(p['final'].get('result')))
        received = _clean(x) and _datagram_received(x, context, 'counterpart', content_bytes)
        ok = accepted and received
        exact = received and x.get('tool_exact') is True
        claims = {'0x3E+OK': accepted, 'rfForward': bool(exact), 'exactBytes': bool(exact)}
    elif base == 'C4-send-err':
        failure = (p['final'] or {}).get('failure') or {}
        session = failure.get('session') or {}
        send = _send_facts((p['final'] or {}).get('result'))
        expected_code = context['controlledErr']['expectedErrorCode'] if context['controlledErr'] else None
        ok = (p['exit'] == 69 and p['cleanup'] == 'succeeded' and not p['problems']
              and session.get('kind') == 'deviceRejected' and type(session.get('deviceErrorCode')) is int
              and (expected_code is None or session['deviceErrorCode'] == expected_code)
              and bool(send) and send.get('localWriteCompleted') is True)
        claims = {'controlledErr': ok}
    elif base == 'C5-listen':
        accepted = _clean(x) and _accepted(_send_facts((x['final'] or {}).get('result')))
        received = _clean(p) and _datagram_received(p, context, 'product', content_bytes)
        ok = accepted and received
        claims = {'0x1B': received, 'rfReturn': False, 'exactBytes': False}
    elif base in ('C6-ping', 'C8-ping-boundary', 'C9-ping-recorded'):
        ok = evaluate_ping(p) and _clean(x) and _responder(x, 1)
        claims = {'exactPingPong': ok, 'rfForward': ok, 'rfReturn': ok, 'contentBytes': content_bytes,
                  **({k: v for k, v in reception_inference(p).items()} if ok else {})}
        if base == 'C9-ping-recorded':
            persisted = _persisted(p, facts_by_label, context)
            claims['persistence'] = persisted
            ok = ok and persisted
    elif base == 'C7-respond':
        ok = _clean(p) and _responder(p, 1) and evaluate_ping(x)
        claims = {'exactPingPong': ok, 'rfForward': ok, 'rfReturn': ok, 'contentBytes': content_bytes,
                  **(reception_inference(p) if ok else {})}
    elif base == 'C10-response-timeout':
        result = (p['final'] or {}).get('result') or {}
        expired = (_clean(p, 69) and result.get('reason') == 'responseTimeout'
                   and result.get('roundTripSucceeded') is False and result.get('matchingPongObserved') is False
                   and result.get('applicationRttUs') is None
                   and (_send_facts(result) or {}).get('localWriteCompleted') is True)
        responded = _clean(x) and _responder(x, 1)
        ok = expired and responded
        claims = {'responseBudgetExpiry': expired,
                  'acceptanceBeforeExpiry': _accepted(_send_facts(result)),
                  'counterpartResponded': responded}
    elif base == 'C11-cancel':
        result = (p['final'] or {}).get('result') or {}
        ok = (evaluate_ping(x) and p['exit'] == 130 and p['cleanup'] == 'succeeded' and not p['problems']
              and (p['final'] or {}).get('reason') == 'sigint' and result.get('reason') == 'canceled'
              and _responder(p, 1)
              and (result.get('lastSend') or {}).get('pendingAtTermination') is False)
        claims = {'activeCancel': ok, **(reception_inference(p) if ok else {})}
    elif base == 'C12-fault':
        failure = p.get('watchFailure') or {}
        ok = (p['exit'] == 69 and p['cleanup'] == 'succeeded' and not p['problems'] and p.get('watchReady')
              and failure.get('kind') in ('disconnected', 'transport'))
        claims = {'faultBoundary': ok, 'failureKind': failure.get('kind')}
    if not ok:
        reasons.append('case-specific evidence did not establish the expected outcome')
        return 'FAIL', reasons, claims
    return 'PASS', reasons, claims


def _listen_datagrams(records):
    return [r for r in records if r.get('event') == 'datagram']


def _datagram_matches(datagram, context, side, content_bytes):
    return (datagram.get('channelIndex') == context['channels'][f'{side}Receive']
            and datagram.get('dataType') == context['content']['rawDataType']
            and datagram.get('payloadLength') == content_bytes)


def _datagram_received(facts, context, side, content_bytes):
    if facts.get('role') == 'counterpart' and (facts.get('final') or {}).get('tool') == 'openhop_peer':
        exact = ((facts['final'].get('result') or {}).get('exactPayloadMatched') is True)
        facts['tool_exact'] = exact
        return exact
    return any(_datagram_matches(d, context, side, content_bytes) for d in facts.get('datagrams', ()))


def _persisted(product, facts_by_label, context):
    run_id = product.get('runId')
    history, export = facts_by_label.get('H1'), facts_by_label.get('H2')
    if not run_id or not history or not export or not _clean(history) or not _clean(export):
        return False
    rows = [r for r in history['historyRuns'] if r.get('runId') == run_id]
    runs = [r for r in export['historyRuns'] if r.get('runId') == run_id]
    return (len(rows) == 1 and len(runs) == 1 and rows[0].get('recordState') == 'settled'
            and (rows[0].get('result') or {}).get('reason') == 'completed'
            and (runs[0].get('result') or {}).get('reason') == 'completed'
            and (rows[0].get('cleanup') or {}).get('aggregate') == 'succeeded')


# Receipts ---------------------------------------------------------------------------

RECEIPT_COMMON = ('format', 'formatVersion', 'kind', 'caseId', 'planSha256', 'deploymentDigest',
                  'startedUtc', 'endedUtc', 'touchesCompanion', 'unresolvedRemoteWork', 'attribution',
                  'evidenceFiles', 'body')
RECEIPT_KINDS = {'metadata', 'exclusive-start', 'quiescence', 'ownership', 'app', 'fault', 'response-budget', 'raw-rf'}
CASE_OBSERVATION_RECEIPTS = {'C3-send': 'raw-rf', 'C5-listen': 'raw-rf',
                             'C10-response-timeout': 'response-budget', 'C12-fault': 'fault'}
OBSERVATION_CLAIMS = {'fault': 'faultReceipt', 'response-budget': 'responseBudgetReceipt', 'raw-rf': 'rawRfReceipt'}


def validate_receipt(receipt):
    _require_keys(receipt, 'receipt', RECEIPT_COMMON)
    if receipt['format'] != RECEIPT_FORMAT or receipt['formatVersion'] != FORMAT_VERSION:
        raise AcceptanceError('Not a version 1 receipt.')
    if receipt['kind'] not in RECEIPT_KINDS:
        raise AcceptanceError('Unknown receipt kind.')
    parse_utc(receipt['startedUtc'], 'startedUtc')
    parse_utc(receipt['endedUtc'], 'endedUtc')
    if receipt['unresolvedRemoteWork'] not in (True, False, None) or type(receipt['touchesCompanion']) is not bool:
        raise AcceptanceError('Receipt work facts must be booleans or null.')
    attribution = _require_keys(receipt['attribution'], 'attribution', ('source', 'method', 'reference'))
    if attribution['source'] not in INDEPENDENT_SOURCES | NON_EVIDENCE_SOURCES | {'operator-report'}:
        raise AcceptanceError('Unknown attribution source.')
    if not isinstance(receipt['evidenceFiles'], list):
        raise AcceptanceError('evidenceFiles must be a list.')
    names = {}
    for item in receipt['evidenceFiles']:
        _require_keys(item, 'evidenceFiles[]', ('path', 'sha256'))
        if (not isinstance(item['path'], str) or not Path(item['path']).name
                or not isinstance(item['sha256'], str) or not re.fullmatch(r'[0-9a-f]{64}', item['sha256'])):
            raise AcceptanceError('Receipt attachments need a file path and a SHA-256 digest.')
        # Two names can alias on a case-insensitive, Unicode-normalizing volume.
        name = unicodedata.normalize('NFC', _attachment_name(item)).casefold()
        digest = item['sha256']
        if names.setdefault(name, digest) != digest:
            raise AcceptanceError('Receipt has an ambiguous retained attachment name.')
    if not isinstance(receipt['body'], dict):
        raise AcceptanceError('Receipt body must be an object.')
    _validate_body(receipt['kind'], receipt['body'])


def _shape(value, name, kind):
    if not isinstance(value, kind):
        raise AcceptanceError(f'Receipt body field {name} has the wrong type.')
    return value


def _validate_body(kind, body):
    """Structural checks only, so that evaluation never fails on a malformed receipt."""
    def stamp(container, key, name):
        parse_utc(_shape(container, name, dict).get(key), f'{name}.{key}')
    if kind == 'metadata':
        for name, item in _shape(body.get('items'), 'items', dict).items():
            _shape(item, f'items.{name}', dict)
    elif kind == 'exclusive-start':
        for item in _shape(body.get('interfaces'), 'interfaces', list):
            _shape(item, 'interfaces[]', dict)
        stamp(body.get('serverIdle'), 'observedUtc', 'serverIdle')
        _shape(body.get('inboxConsent'), 'inboxConsent', dict)
        stamp(body.get('window'), 'notBeforeUtc', 'window')
        stamp(body.get('window'), 'notAfterUtc', 'window')
    elif kind == 'quiescence':
        _shape(body.get('beforeCase'), 'beforeCase', str)
        stamp(body.get('remoteQuiescence'), 'observedUtc', 'remoteQuiescence')
    elif kind == 'ownership':
        _shape(body.get('mode'), 'mode', str)
        for item in _shape(body.get('events'), 'events', list):
            _shape(item, 'events[]', dict)
    elif kind == 'app':
        _shape(body.get('app'), 'app', dict)
        for key in ('check', 'diagnostic', 'history', 'export', 'cancel', 'quit', 'reopen'):
            if key in body:
                _shape(body[key], key, dict)
    elif kind == 'fault':
        _shape(body.get('boundary'), 'boundary', str)
        parse_utc(body.get('actionUtc'), 'actionUtc')
    elif kind == 'raw-rf':
        for field in ('payloadSha256', 'listenerEvidenceSha256'):
            if field == 'listenerEvidenceSha256' and field not in body:
                continue  # Retain earlier RF-only receipts for reconciliation.
            digest = body.get(field)
            if not isinstance(digest, str) or not re.fullmatch(r'[0-9a-f]{64}', digest):
                raise AcceptanceError(f'A raw RF receipt needs a valid {field}.')
        parse_utc(body.get('transmittedUtc'), 'transmittedUtc')
        parse_utc(body.get('receivedUtc'), 'receivedUtc')
    elif kind == 'response-budget':
        if 'firstTransmissionUtc' in body:
            if {'deferredUtc', 'deferredMicroseconds'} & body.keys():
                raise AcceptanceError('Record either a send deferral or a late transmission.')
            parse_utc(body['firstTransmissionUtc'], 'firstTransmissionUtc')
        else:
            parse_utc(body.get('deferredUtc'), 'deferredUtc')
            if not _int(body.get('deferredMicroseconds'), 1, 86_400_000_000):
                raise AcceptanceError('deferredMicroseconds must describe a positive delay.')


def _app_receipt_in_scope(receipt, plan):
    return receipt['deploymentDigest'] == plan['context']['deploymentDigest']


def _app_target_mismatch(body, target):
    if body.get('targetAlias') != target['alias']:
        return 'the App attempt is not mapped to the planned endpoint alias'
    if target['addressPolicy'] == 'single-address-verified' and (
            not target.get('resolvedAddress') or body.get('targetAddress') != target['resolvedAddress']):
        return 'the App attempt lacks the reviewed DNS target address'
    return None


def _app_receipt_observes_reservation(receipt, plan, case, reserved_at):
    return (_app_target_mismatch(receipt['body'], plan['context']['target']) is None
            and _independent(receipt) and receipt['touchesCompanion'] is case['touchesCompanion']
            and parse_utc(reserved_at, 'reservation') <= parse_utc(receipt['startedUtc'], 'startedUtc')
            <= parse_utc(receipt['endedUtc'], 'endedUtc'))


def _invalid_receipt_registry_fields(entry):
    return [key for key in ('kind', 'planSha256', 'caseId', 'receiptId', 'receiptSha256')
            if not isinstance(entry.get(key), str) or not entry[key]]


def _read_retained_receipt(folder, entry):
    receipt, raw = read_json(folder / 'receipt.json')
    if sha256(raw) != entry.get('receiptSha256'):
        raise AcceptanceError('Retained receipt changed.')
    validate_receipt(receipt)
    if any(receipt[key] != entry.get(key) for key in ('kind', 'planSha256', 'caseId')):
        raise AcceptanceError('Retained receipt identity differs from its registry entry.')
    return receipt


def ingest(plan_path, case_id, evidence, receipt_path):
    plan, plan_sha = load_plan(plan_path)
    root = _evidence_root(plan, evidence)
    case = next((c for c in plan['cases'] if c['id'] == case_id), None)
    receipt, raw = read_json(receipt_path)
    validate_receipt(receipt)
    if case is None and receipt['kind'] != 'quiescence':
        raise AcceptanceError('Unknown case.')
    if receipt['planSha256'] != plan_sha or receipt['caseId'] != case_id:
        raise AcceptanceError('The receipt names a different plan or case.')
    if case is None:
        expected = 'quiescence'
    else:
        expected = {'receipt': case.get('receipt'), 'app': 'app'}.get(
            case['kind'], CASE_OBSERVATION_RECEIPTS.get(case['base']))
    if receipt['kind'] != expected:
        raise AcceptanceError(f'{case_id} accepts a {expected} receipt, not {receipt["kind"]}.')
    if expected == 'app' and not _app_receipt_in_scope(receipt, plan):
        raise AcceptanceError('App receipt does not match the planned deployment.')
    if expected == 'quiescence' and not re.fullmatch(r'Q-[A-Za-z0-9_.-]{1,80}', case_id):
        raise AcceptanceError('Name boundary receipts Q-<label>; they are not plan cases.')
    attachments = {}
    for item in receipt['evidenceFiles']:
        # Verify every attachment before anything is written to the evidence root.
        source = Path(item['path'])
        data = source.read_bytes()
        if sha256(data) != item['sha256']:
            raise AcceptanceError(f'{source} differs from its recorded hash.')
        attachments[_attachment_name(item)] = data
    with _lock_evidence(root):
        registry = read_registry(root)
        prior = [e for e in registry if e['event'] == 'ingested' and e.get('planSha256') == plan_sha
                 and e.get('caseId') == case_id]
        if any(_invalid_receipt_registry_fields(e) for e in prior):
            raise AcceptanceError('Reconcile malformed receipt registry entries before ingesting for this case.')
        prior = [e for e in prior if e['kind'] == receipt['kind']]
        if expected == 'app':
            reservation = next((e for e in registry if e['event'] == 'started'
                                and e['planSha256'] == plan_sha and e['caseId'] == case_id), None)

            def matches_app_run(app_receipt):
                return (_app_receipt_in_scope(app_receipt, plan)
                        and (reservation is None
                             or _app_receipt_observes_reservation(app_receipt, plan, case, reservation['utc'])))

            if not matches_app_run(receipt):
                mismatch = _app_target_mismatch(receipt['body'], plan['context']['target'])
                if mismatch is not None:
                    raise AcceptanceError(f'App target mismatch: {mismatch}.')
                raise AcceptanceError('App receipt must independently observe the reserved App run.')
            # Older versions could register receipts that do not identify the reserved run.
            prior = [e for e in prior if matches_app_run(
                _read_retained_receipt(root / 'receipts' / case_id / e['receiptId'], e))]
        supplements = None
        if prior:
            if len(prior) != 1 or receipt['kind'] != 'raw-rf':
                raise AcceptanceError('This case already has a receipt; use retest or a new quiescence case ID.')
            supplements = prior[0]['receiptId']
            _validate_raw_rf_supplement(root, plan, case, receipt, attachments, registry, supplements)
        return _retain_receipt(root, plan_path, plan, plan_sha, receipt, raw, attachments, supplements=supplements)


def _attachment_name(item):
    return f"file-{item['sha256'][:16]}-{Path(item['path']).name}"


def _retain_receipt(root, plan_path, plan, plan_sha, receipt, raw, attachments, *, supplements=None):
    case_id = receipt['caseId']
    receipt_id = _invocation_id()
    receipt_digest = sha256(raw)
    app_integrity = None
    if receipt['kind'] == 'app':
        app = plan['products'].get('app') or {}
        planned = _planned_app_inventory_digest(plan)
        try:
            observed = sha256(canonical(inventory(app['bundle']))) if app else None
        except (OSError, AcceptanceError):
            observed = None
        result = 'unavailable' if observed is None else 'verified' if observed == planned else 'changed'
        app_integrity = canonical({'version': 2, 'checkedUtc': utc(), 'inventory': result,
                                   'planSha256': plan_sha, 'receiptId': receipt_id,
                                   'receiptSha256': receipt_digest, 'plannedInventorySha256': planned,
                                   'observedInventorySha256': observed}) + b'\n'
    folder = root / 'receipts' / case_id / receipt_id
    folder.mkdir(parents=True)
    (folder / 'receipt.json').write_bytes(raw)
    for name, data in attachments.items():
        (folder / name).write_bytes(data)
    integrity_fields = {}
    if app_integrity is not None:
        (folder / 'app-integrity.json').write_bytes(app_integrity)
        integrity_fields['appIntegritySha256'] = sha256(app_integrity)
    if supplements is not None:
        integrity_fields['supplementsReceiptId'] = supplements
    append_registry(root, {'event': 'ingested', 'planSha256': plan_sha, 'planPath': str(Path(plan_path).resolve()),
                           'caseId': case_id, 'kind': receipt['kind'], 'receiptId': receipt_id,
                           'receiptSha256': receipt_digest, 'utc': utc(), **integrity_fields})
    return folder


def _retained_attachment_matches(path, digest):
    try:
        return not path.is_symlink() and path.is_file() and sha256(path.read_bytes()) == digest
    except OSError:
        return False


def _retained_app_integrity(folder, entry, plan):
    planned = _planned_app_inventory_digest(plan)
    path = folder / 'app-integrity.json'
    if path.is_symlink() or not path.is_file():
        raise AcceptanceError('App integrity record is missing or is not a retained file.')
    record, raw = read_json(path)
    expected = entry.get('appIntegritySha256')
    if 'appIntegritySha256' in entry and sha256(raw) != expected:
        raise AcceptanceError('App integrity record changed.')
    if isinstance(record, dict) and 'version' not in record:
        _require_keys(record, 'Legacy App integrity record', ('checkedUtc', 'inventory'))
        parse_utc(record['checkedUtc'], 'checkedUtc')
        if record['inventory'] not in ('verified', 'changed'):
            raise AcceptanceError('Unknown App inventory result.')
        return 'unbound' if expected is None else record['inventory']
    identity = {key: entry[key] for key in ('planSha256', 'receiptId', 'receiptSha256')}
    identity['plannedInventorySha256'] = planned
    _require_keys(record, 'App integrity record',
                  ('version', 'checkedUtc', 'inventory', 'observedInventorySha256', *identity))
    if record['version'] != 2 or expected is None or any(record[key] != value for key, value in identity.items()):
        raise AcceptanceError('App integrity record does not match the plan, receipt or App inventory.')
    parse_utc(record['checkedUtc'], 'checkedUtc')
    observed = record['observedInventorySha256']
    if observed is not None and (not isinstance(observed, str) or not re.fullmatch(r'[0-9a-f]{64}', observed)):
        raise AcceptanceError('Malformed observed App inventory digest.')
    result = 'unavailable' if observed is None else 'verified' if observed == planned else 'changed'
    if result != record['inventory']:
        raise AcceptanceError('App inventory result contradicts the measured digest.')
    return result


def _independent(receipt):
    source = receipt['attribution']['source']
    return source in INDEPENDENT_SOURCES and bool(receipt['attribution']['method'])


def _process_window(path):
    try:
        meta, _ = read_json(path)
        if not isinstance(meta, dict) or meta.get('notStarted'):
            return None
        return (parse_utc(meta.get('startedUtc'), 'startedUtc'), parse_utc(meta.get('endedUtc'), 'endedUtc'))
    except (OSError, ValueError):
        return None


def _listener_delivery_matches(receipt, case, context, folder, listener, earliest, latest, raw):
    body = receipt['body']
    if raw is None or len(raw) > MAX_INPUT_BYTES or sha256(raw) != body.get('listenerEvidenceSha256'):
        return False
    try:
        delivery = json.loads(raw)
        _require_keys(delivery, 'Listener evidence', ('invocationId', 'deliveredUtc', 'datagramIndex', 'payloadSha256'))
        if delivery['invocationId'] != folder.name or delivery['payloadSha256'] != body['payloadSha256']:
            return False
        if not earliest <= parse_utc(delivery['deliveredUtc'], 'deliveredUtc') <= latest:
            return False
        notes, _ = read_json(folder / 'notes.json')
        before_send = notes.get('datagramsBeforeSend', 0) if isinstance(notes, dict) else None
        stdout = folder / f"{listener['label']}.stdout.txt"
        records, bad = json_lines(stdout.read_text(errors='replace'))
    except (OSError, ValueError):
        return False
    datagrams = _listen_datagrams(records)
    index = delivery['datagramIndex']
    return (not bad and _int(before_send, 0, len(datagrams)) and _int(index, before_send, len(datagrams) - 1)
            and _datagram_matches(datagrams[index], context, listener['role'], case['recipe']['content']['bytes']))


def _raw_rf_matches(receipt, case, plan, folder, listener_bytes):
    if receipt['attribution']['source'] != plan['context']['observation']['rfReceipt']:
        return False
    body = receipt['body']
    if body['payloadSha256'] != sha256(bytes.fromhex(case['recipe']['content']['hex'])):
        return False
    sent = parse_utc(body['transmittedUtc'], 'transmittedUtc')
    received = parse_utc(body['receivedUtc'], 'receivedUtc')
    receipt_end = parse_utc(receipt['endedUtc'], 'endedUtc')
    if not parse_utc(receipt['startedUtc'], 'startedUtc') <= sent <= received <= receipt_end:
        return False
    sender = next(i for i in case['invocations'] if i['operation'] == 'send')
    listener = next(i for i in case['invocations'] if i['operation'] == 'listen')
    send_window = _process_window(folder / f"{sender['label']}.process.json")
    listen_window = _process_window(folder / f"{listener['label']}.process.json")
    if (send_window is None or not send_window[0] <= sent <= send_window[1] or
            listen_window is None or not listen_window[0] <= received <= listen_window[1]):
        return False
    return _listener_delivery_matches(receipt, case, plan['context'], folder, listener,
                                     received, min(listen_window[1], receipt_end), listener_bytes)


def _case_observation_matches(receipt, case, plan, entry, run, root, *, receipt_folder=None, attachments=None):
    if (not case or not run or not entry or not _independent(receipt)
            or receipt['deploymentDigest'] != plan['context']['deploymentDigest']
            or receipt['touchesCompanion'] or not receipt['evidenceFiles'] or not run.get('startedUtc')):
        return False
    body, kind = receipt['body'], receipt['kind']
    if CASE_OBSERVATION_RECEIPTS.get(case['base']) != kind:
        return False
    folder = root / case['id'] / entry['invocationId']
    if kind == 'raw-rf':
        digest = body.get('listenerEvidenceSha256')
        attachment = next((item for item in receipt['evidenceFiles'] if item['sha256'] == digest), None)
        if attachment is None or (attachments is None and receipt_folder is None):
            return False
        name = _attachment_name(attachment)
        try:
            raw = attachments.get(name) if attachments is not None else (receipt_folder / name).read_bytes()
        except OSError:
            return False
        return _raw_rf_matches(receipt, case, plan, folder, raw)
    observed_key = 'actionUtc' if kind == 'fault' else (
        'firstTransmissionUtc' if 'firstTransmissionUtc' in body else 'deferredUtc')
    observed = parse_utc(body[observed_key], observed_key)
    window = _process_window(folder / 'P.process.json')
    if (window is None or not parse_utc(receipt['startedUtc'], 'startedUtc') <= observed
            <= parse_utc(receipt['endedUtc'], 'endedUtc')):
        return False
    _, product_end = window
    source = receipt['attribution']['source']
    if observed_key == 'firstTransmissionUtc':
        return (source == plan['context']['observation']['rfReceipt'] and run.get('endedUtc')
                and product_end < observed <= parse_utc(run['endedUtc'], 'endedUtc'))
    if not parse_utc(run['startedUtc'], 'startedUtc') <= observed <= product_end:
        return False
    if kind == 'response-budget':
        return (source == plan['context']['observation']['rfReceipt']
                and body['deferredMicroseconds'] > case['recipe']['responseSeconds'] * 1_000_000)
    ready = folder / 'watch-ready.json'
    return (any(f in plan['context']['faults'] and f['boundary'] == body['boundary']
                and f['observation'] == source for f in entry.get('approvedFaults', []))
            and ready.exists()
            and parse_utc(json.loads(ready.read_text())['observedUtc'], 'observedUtc') <= observed)


def _same_raw_rf_observation(receipt, original):
    return (receipt['deploymentDigest'] == original['deploymentDigest']
            and all(receipt['body'][key] == original['body'][key]
                    for key in ('payloadSha256', 'transmittedUtc', 'receivedUtc')))


def _validate_raw_rf_supplement(root, plan, case, receipt, attachments, registry, original_id):
    plan_sha, case_id = receipt['planSha256'], receipt['caseId']
    state = evaluate_evidence(root, [(plan, plan_sha)])
    if state['problems']:
        raise AcceptanceError('Reconcile evidence integrity before supplementing a raw RF receipt.')
    original = next((item['receipt'] for item in state['receipts']
                     if (item['planSha256'], item['caseId'], item['receiptId']) == (plan_sha, case_id, original_id)),
                    None)
    if original is None or 'listenerEvidenceSha256' in original['body']:
        raise AcceptanceError('Only an existing RF-only receipt can be supplemented.')
    if not _same_raw_rf_observation(receipt, original):
        raise AcceptanceError('A raw RF supplement must preserve the original RF observations.')
    entry = next((e for e in registry if e['event'] == 'started'
                  and (e['planSha256'], e['caseId']) == (plan_sha, case_id)), None)
    run = state['verdicts'].get(f'{plan_sha}:{case_id}')
    if not _case_observation_matches(receipt, case, plan, entry, run, root, attachments=attachments):
        raise AcceptanceError('The supplement needs verified listener delivery for the original invocation.')


def evaluate_receipt(case, receipt, plan, verdict_of):
    reasons = []
    if receipt['deploymentDigest'] != plan['context']['deploymentDigest']:
        return 'UNVERIFIED', ['receipt describes a different deployment identity'], {}
    kind, body = receipt['kind'], receipt['body']
    if kind == 'metadata':
        items = body.get('items')
        if not isinstance(items, dict) or body.get('rawCompanionOpen') is not False:
            return 'FAIL', ['metadata must come from reads that open no binary Companion session'], {}
        ledger = {}
        for name, item in items.items():
            current = isinstance(item, dict) and item.get('method') in METADATA_METHODS and item.get('observedUtc')
            ledger[name] = 'CURRENT_METADATA_VERIFIED' if current else 'PENDING_VERIFICATION'
        return 'PASS', [], {'metadata': ledger}
    if kind in ('exclusive-start', 'quiescence'):
        if not _independent(receipt):
            return 'UNCONFIRMED', [f"{receipt['attribution']['source']} cannot establish remote quiescence"], {}
    if kind == 'exclusive-start':
        interfaces = body.get('interfaces') or []
        bad = [i for i in interfaces if i.get('role') != 'product' and i.get('state') not in ('excluded', 'isolated', 'disabled')]
        if not interfaces or bad or body.get('otherClientsExcluded') is not True:
            reasons.append('another interface or client is not excluded or isolated')
        covered = {i.get('name') for i in interfaces if i.get('role') == 'product'
                   or i.get('state') in ('excluded', 'isolated', 'disabled')}
        planned = {i['name'] for i in plan['context'].get('interfaces', [])}
        if planned - covered:
            reasons.append('planned interfaces are absent from the exclusivity receipt: '
                           + ', '.join(sorted(planned - covered)))
        idle = body.get('serverIdle') or {}
        if idle.get('pendingCommands') != 0 or idle.get('queuedReplies') != 0 or not idle.get('observedUtc'):
            reasons.append('server idle state is not established')
        elif not (parse_utc(receipt['startedUtc'], 'startedUtc') <= parse_utc(idle['observedUtc'], 'observedUtc')
                  <= parse_utc(receipt['endedUtc'], 'endedUtc')):
            reasons.append('the idle observation lies outside the receipt span')
        consent = body.get('inboxConsent') or {}
        if consent.get('product') is not True or consent.get('syntheticOnly') is not True:
            reasons.append('test inbox consent is missing')
        window = body.get('window') or {}
        try:
            parse_utc(window.get('notBeforeUtc'), 'window')
            parse_utc(window.get('notAfterUtc'), 'window')
        except AcceptanceError:
            reasons.append('exclusive window is not bounded')
        return ('FAIL' if reasons else 'PASS'), reasons, {'exclusiveStart': not reasons}
    if kind == 'quiescence':
        quiet = body.get('remoteQuiescence') or {}
        if quiet.get('pendingCommands') != 0 or quiet.get('queuedReplies') != 0 or not quiet.get('observedUtc') \
                or not isinstance(body.get('beforeCase'), str):
            return 'FAIL', ['quiescence needs zero pending work, zero queued replies and its target case'], {}
        return 'PASS', [], {'quiescence': True}
    if kind == 'ownership':
        return evaluate_ownership(case['scenario'], receipt)
    if kind == 'app':
        return evaluate_app(case, receipt, plan, verdict_of)
    return 'UNVERIFIED', ['receipt kind does not decide this case'], {}


OWNERS = {'A', 'B', 'other'}
PHASES = {'accepted', 'dispatched', 'generated', 'enqueued', 'written', 'discarded', 'localRelease',
          'peerDisconnected', 'admissionBlocked', 'admissionGranted', 'remoteQuiescent', 'consumed', 'excluded'}


def evaluate_ownership(scenario, receipt):
    """Classify attributed server events; mirrors the 2B.2 fixture's reply verdicts."""
    body = receipt['body']
    if not _independent(receipt):
        return 'UNCONFIRMED', [f"{receipt['attribution']['source']} is not independent attribution"], {}
    mode = body.get('mode')
    events = body.get('events')
    if mode not in ('reply-binding', 'admission-boundary', 'exclusion') or not isinstance(events, list) or not events:
        return 'UNVERIFIED', ['no attributed ordering'], {}
    for event in events:
        if not isinstance(event, dict) or event.get('phase') not in PHASES or event.get('owner') not in OWNERS:
            return 'UNVERIFIED', ['unknown event phase or owner'], {}
        if 'destination' in event and event['destination'] not in OWNERS:
            return 'UNVERIFIED', ['unknown reply destination'], {}

    def index(phase, owner, **match):
        for position, event in enumerate(events):
            if event['phase'] == phase and event['owner'] == owner and all(event.get(k) == v for k, v in match.items()):
                return position
        return None
    # Any old reply or inbox entry reaching another owner is contamination,
    # even when the product Session type-matched it as its own result.
    for event in events:
        if event['phase'] in ('written', 'consumed') and event.get('destination') not in (None, event['owner']):
            return 'UNCONFIRMED', [f"{event['owner']} work reached {event['destination']}"], {
                'ownershipContamination': True}
    for position, event in enumerate(events):
        if event['phase'] == 'enqueued' and event.get('destination') not in (None, event['owner']):
            later = events[position + 1:]
            if not any(e['phase'] == 'discarded' and e['owner'] == event['owner'] for e in later):
                return 'UNCONFIRMED', [f"{event['owner']} reply queued for {event['destination']}"], {
                    'ownershipContamination': True}

    def before(first, second):
        return first is not None and second is not None and first < second

    def disposed_after(owner, after, before_index=None, *, delivery_phases=('written',)):
        return after is not None and any(
            event['owner'] == owner
            and (event['phase'] == 'discarded'
                 or (event['phase'] in delivery_phases and event.get('destination') == owner))
            for event in events[after + 1:before_index])

    a_dispatch = index('dispatched', 'A')
    b_accept = index('accepted', 'B')
    b_own = index('written', 'B', destination='B')
    quiet = index('remoteQuiescent', 'A')
    blocked, granted = index('admissionBlocked', 'B'), index('admissionGranted', 'B')
    admission = (mode == 'admission-boundary' and before(a_dispatch, blocked) and before(blocked, quiet)
                 and before(quiet, granted) and disposed_after('A', blocked, quiet) and before(granted, b_own))
    complete = False
    if scenario == 1:
        a_generated = index('generated', 'A')
        complete = admission or (mode == 'reply-binding' and before(a_dispatch, b_accept)
                                 and before(b_accept, a_generated) and disposed_after('A', a_generated)
                                 and before(b_accept, b_own))
    elif scenario == 2:
        a_enqueued = index('enqueued', 'A')
        complete = (admission and before(a_dispatch, a_enqueued) and before(a_enqueued, blocked)) or (
            mode == 'reply-binding' and before(a_enqueued, b_accept) and disposed_after('A', b_accept)
            and before(b_accept, b_own))
    elif scenario == 3:
        complete = (disposed_after('A', a_dispatch, quiet) and before(index('localRelease', 'A'), b_accept)
                    and before(quiet, b_accept) and before(b_accept, b_own))
    elif scenario == 4:
        release = index('localRelease', 'A')
        complete = before(a_dispatch, release) and (
            (admission and before(release, quiet) and disposed_after('A', release, quiet)) or
            (mode == 'reply-binding' and before(release, b_accept) and disposed_after('A', b_accept)
             and before(b_accept, b_own)))
    elif scenario == 5:
        excluded = index('excluded', 'other')
        b_dispatch, other = index('dispatched', 'B'), index('dispatched', 'other')
        complete = ((mode == 'exclusion' and excluded is not None and index('admissionBlocked', 'other') is not None)
                    or (mode == 'reply-binding' and before(b_dispatch, other) and before(other, b_own)
                        and disposed_after('other', other, delivery_phases=('written', 'consumed'))))
    if not complete:
        return 'UNVERIFIED', ['the required ordering was not observed'], {}
    scope = {'reply-binding': 'reply-isolation', 'admission-boundary': 'constrained-admission',
             'exclusion': 'enforced-exclusion'}[mode]
    return 'PASS', [], {'ownershipScope': scope}


APP_REQUIRED = {
    'A1-app-check': lambda b: (_get(b, 'check.initializationCompleted') is True and _get(b, 'check.targetKind') == 'tcp'
                               and _get(b, 'check.sessionCleanup') == 'succeeded'
                               and _get(b, 'check.observerCleanup') == 'succeeded'
                               and _get(b, 'check.gateReleased') is True),
    'A2-app-diagnostic': lambda b: (_get(b, 'diagnostic.operation') == 'ping' and _get(b, 'diagnostic.recorded') is True
                                    and isinstance(_get(b, 'diagnostic.runId'), str)
                                    and _get(b, 'diagnostic.roundTripSucceeded') is True
                                    and _get(b, 'diagnostic.exactContentValidated') is True
                                    and _get(b, 'diagnostic.localAcceptance') is True
                                    and _get(b, 'diagnostic.cleanup') == 'succeeded'
                                    and _get(b, 'history.runIdVisible') is True
                                    and _get(b, 'export.runIdPresent') is True
                                    and _get(b, 'export.endpointAbsent') is True),
    'A3-app-cancel': lambda b: (_get(b, 'cancel.activeAtCancel') is True and _get(b, 'cancel.naturalCompletionFirst') is False
                                and _get(b, 'cancel.reason') == 'canceled' and _get(b, 'cancel.cleanup') == 'succeeded'
                                and _get(b, 'cancel.gateReleased') is True),
    'A4-app-quit': lambda b: (_get(b, 'quit.activeWorkAtQuit') is True and _get(b, 'quit.resourcesReleased') is True
                              and _get(b, 'quit.workerExited') is True and _get(b, 'quit.pendingRequests') == 0
                              and _get(b, 'quit.receivePorts') == 0 and _get(b, 'quit.appExitCode') == 0
                              and _get(b, 'reopen.afterOwnerExit') is True
                              and _get(b, 'reopen.copiedActiveDatabase') is False
                              and _get(b, 'reopen.quickCheck') == 'ok'
                              and type(_get(b, 'reopen.userVersion')) is int
                              and _get(b, 'reopen.userVersion') == 2),
}


def _get(value, dotted):
    for part in dotted.split('.'):
        if not isinstance(value, dict):
            return None
        value = value.get(part)
    return value


def evaluate_app(case, receipt, plan, verdict_of):
    body = receipt['body']
    app = plan['products'].get('app') or {}
    reasons = []
    if _get(body, 'app.inventorySha256') != app.get('inventorySha256') or _get(body, 'app.codesignVerified') is not True:
        reasons.append('App bytes or signature do not match the planned signed Release App')
    if not _has_source_commit(app):
        reasons.append('The App source commit was not recorded.')
    if _get(body, 'app.developmentTransport') is not False or _get(body, 'app.fakeProbe') is not False:
        reasons.append('the App must use its production runtime, worker and factory')
    target_mismatch = _app_target_mismatch(body, plan['context']['target'])
    if target_mismatch is not None:
        reasons.append(target_mismatch)
    if not APP_REQUIRED[case['base']](body):
        reasons.append('App receipt lacks the required observations')
    claims = {}
    if case['base'] == 'A2-app-diagnostic':
        counterpart = verdict_of(case_id=case['id'], counterpart=True)
        if (counterpart is None or counterpart.get('verdict') != 'PASS'
                or counterpart.get('counterpartResponded') is not True):
            reasons.append('the counterpart responder evidence is missing or failed')
        elif not (counterpart.get('startedUtc') and counterpart.get('endedUtc')
                  and parse_utc(counterpart['startedUtc'], 'startedUtc') <= parse_utc(receipt['endedUtc'], 'endedUtc')
                  and parse_utc(receipt['startedUtc'], 'startedUtc') <= parse_utc(counterpart['endedUtc'], 'endedUtc')):
            reasons.append('the counterpart run does not overlap the App attempt')
        ids = (case.get('recipe') or {}).get('ids') or [None, None]
        if [_get(body, 'diagnostic.localId'), _get(body, 'diagnostic.peerId')] != ids:
            reasons.append('the App attempt did not use the planned diagnostic IDs')
        claims['runId'] = _get(body, 'diagnostic.runId')
    if case['base'] == 'A4-app-quit':
        diagnostic = verdict_of(base='A2-app-diagnostic')
        run_id = (diagnostic or {}).get('runId') if (diagnostic or {}).get('verdict') == 'PASS' else None
        if run_id is None:
            reasons.append('no passing App diagnostic run is available to verify after reopen')
        elif run_id not in (_get(body, 'reopen.historyRunIds') or []) or \
                run_id not in (_get(body, 'reopen.exportRunIds') or []):
            reasons.append('the reopened History or export lacks the App diagnostic run')
    return ('FAIL' if reasons else 'PASS'), reasons, claims


# Evidence evaluation -----------------------------------------------------------------

APP_SEND_LIMITS = {'A1-app-check': 0, 'A2-app-diagnostic': 1, 'A3-app-cancel': 1, 'A4-app-quit': 1}


def _app_invocation(plan_sha, case, known=None):
    return {'planSha256': plan_sha, 'caseId': case['id'], 'label': 'APP', 'role': 'app',
            'sendKnown': known, 'sendUpperBound': APP_SEND_LIMITS[case['base']] if known is None else known,
            'inboxLimit': 0}


def evaluate_evidence(root, extra_plans=(), digest=None):
    """Offline: reconcile the registry with retained files and compute verdicts.

    Verdicts, gates and receipts are scoped to one deployment digest: the first
    supplied plan's, unless `digest` is given. Evidence for another deployment
    is reconciled for integrity but never satisfies this one.
    """
    root = Path(root)
    registry = []
    problems = []
    damaged_receipts = []
    plans = {sha: plan for plan, sha in extra_plans}
    for entry in read_registry(root):
        if entry['event'] == 'ingested':
            invalid = _invalid_receipt_registry_fields(entry)
            if invalid:
                problems.append(f"receipt registry entry has missing or invalid fields: {', '.join(invalid)}")
                damaged_receipts.append(entry)
                continue
        registry.append(entry)
        sha = entry.get('planSha256')
        if sha and sha not in plans and entry.get('planPath'):
            try:
                plan, actual = load_plan(entry['planPath'])
                if actual == sha:
                    plans[sha] = plan
                else:
                    problems.append(f"plan {entry['planPath']} changed after use")
            except (OSError, AcceptanceError, json.JSONDecodeError):
                problems.append(f"plan {entry['planPath']} is unavailable")
    if digest is None and extra_plans:
        digest = extra_plans[0][0]['context']['deploymentDigest']
    scoped = {sha for sha, plan in plans.items() if plan['context']['deploymentDigest'] == digest}
    started = {}
    finished = set()
    receipts = []
    rf_originals = {}
    for entry in registry:
        if entry['event'] == 'started':
            key = (entry['planSha256'], entry['caseId'])
            if key in started:
                problems.append(f"duplicate invocation of {entry['caseId']}")
            started[key] = entry
        elif entry['event'] == 'finished':
            finished.add((entry['planSha256'], entry['caseId'], entry['invocationId']))
        elif entry['event'] == 'ingested':
            folder = root / 'receipts' / entry['caseId'] / entry['receiptId']
            try:
                receipt = _read_retained_receipt(folder, entry)
            except (OSError, ValueError, TypeError):
                problems.append(f"receipt for {entry['caseId']} is missing, malformed or changed")
                damaged_receipts.append(entry)
                continue
            attachments_ok = True
            for index, item in enumerate(receipt['evidenceFiles'], start=1):
                if not _retained_attachment_matches(folder / _attachment_name(item), item['sha256']):
                    attachments_ok = False
                    problems.append(f"retained attachment {index} for {entry['caseId']} is missing or changed")
            receipt_key = (entry['planSha256'], entry['caseId'])
            if 'supplementsReceiptId' in entry:
                original_id = entry['supplementsReceiptId']
                original = rf_originals.get((*receipt_key, original_id)) if isinstance(original_id, str) else None
                if (original is None or receipt['kind'] != 'raw-rf'
                        or 'listenerEvidenceSha256' not in receipt['body']
                        or not _same_raw_rf_observation(receipt, original)):
                    attachments_ok = False
                    problems.append(f"{entry['caseId']} raw RF supplement lacks its matching retained original")
            elif attachments_ok and receipt['kind'] == 'raw-rf' and 'listenerEvidenceSha256' not in receipt['body']:
                rf_originals[(*receipt_key, entry['receiptId'])] = receipt
            app_integrity = None
            if receipt['kind'] == 'app':
                plan = plans.get(entry['planSha256'])
                if plan is None:
                    problems.append(f"Retained App receipt for {entry['caseId']} has no available matching plan")
                else:
                    try:
                        app_integrity = _retained_app_integrity(folder, entry, plan)
                    except (OSError, ValueError):
                        problems.append(f"App integrity record for {entry['caseId']} is missing, malformed or changed")
            receipts.append({'caseId': entry['caseId'], 'planSha256': entry['planSha256'], 'receipt': receipt,
                             'receiptId': entry['receiptId'], 'folder': folder, 'attachmentsVerified': attachments_ok,
                             'appIntegrity': app_integrity})
    registered_dirs = {root / e['caseId'] / e['invocationId'] for e in started.values()}
    registered_dirs |= {r['folder'] for r in receipts}
    for path in root.rglob('*.process.json'):
        if path.parent not in registered_dirs:
            problems.append(f'unregistered execution evidence {path.parent.relative_to(root)}')
    for path in (root / 'receipts').rglob('receipt.json') if (root / 'receipts').exists() else []:
        if path.parent not in registered_dirs:
            problems.append(f'unregistered receipt {path.parent.relative_to(root)}')

    verdicts, invocations, timeline, cli_cases = {}, [], [], {}
    app_invocations = {}
    app_reservations = {}
    for (sha, case_id), entry in started.items():
        invocation_id = entry['invocationId']
        identity = (sha, invocation_id)
        complete = (sha, case_id, invocation_id) in finished
        if not complete:
            problems.append(f'{case_id} invocation did not record completion')
        plan = plans.get(sha)
        if plan is None or sha not in scoped:
            continue
        case = next((c for c in plan['cases'] if c['id'] == case_id), None)
        folder = root / case_id / invocation_id
        if case is None:
            problems.append(f'{case_id} is not in its plan')
            continue
        facts_by_label, times = {}, []
        for invocation in case['invocations']:
            label, role = invocation['label'], invocation['role']
            meta_path = folder / f'{label}.process.json'
            try:
                meta, _ = read_json(meta_path)
                if not isinstance(meta, dict) or not meta.get('argv'):
                    raise AcceptanceError('invalid process record')
                not_started = meta.get('notStarted')
                if not_started is not None:
                    if not isinstance(not_started, str) or not not_started or meta.get('startedUtc') is not None:
                        raise AcceptanceError('invalid not-started process record')
                else:
                    start_time = parse_utc(meta.get('startedUtc'), 'startedUtc')
                    if complete and parse_utc(meta.get('endedUtc'), 'endedUtc') < start_time:
                        raise AcceptanceError('process end precedes start')
            except (OSError, ValueError):
                problems.append(f'{case_id} {label} process record is missing or malformed')
                invocations.append({'planSha256': sha, 'caseId': case_id, 'label': label, 'role': role,
                                    'sendKnown': None, 'sendUpperBound': invocation['sendLimit'],
                                    'inboxLimit': invocation['inboxLimit']})
                if role == 'product' and case['touchesCompanion']:
                    timeline.append({'caseId': case_id, 'identity': identity, 'startedUtc': entry['utc'],
                                     'endedUtc': None, 'settled': False, 'unresolvedRemoteWork': None})
                continue
            if meta.get('argv') != invocation['argv']:
                problems.append(f'{case_id} {label} argv differs from its plan')
            record = {**invocation, **{k: meta.get(k) for k in ('actualExit', 'forcedTermination', 'notStarted',
                                                                 'startedUtc', 'endedUtc')}}
            for stream in ('stdout', 'stderr'):
                path = folder / f'{label}.{stream}.txt'
                record[stream] = path.read_text(errors='replace') if path.exists() else ''
            facts = invocation_facts(record, plan['context'])
            facts_by_label[label] = facts
            upper = facts['sends'] if facts['sends'] is not None else invocation['sendLimit']
            invocations.append({'planSha256': sha, 'caseId': case_id, 'label': label,
                                'role': role, 'sendKnown': facts['sends'], 'sendUpperBound': upper,
                                'inboxLimit': invocation['inboxLimit']})
            if not facts['notStarted']:
                times.append((meta.get('startedUtc'), meta.get('endedUtc'), role))
            if role == 'product' and case['touchesCompanion'] and not facts['notStarted']:
                timeline.append({'caseId': case_id, 'identity': identity, 'startedUtc': meta.get('startedUtc'),
                                 'endedUtc': meta.get('endedUtc'),
                                 'settled': facts['exit'] is not None and not facts['forced']
                                 and facts['cleanup'] == 'succeeded',
                                 'unresolvedRemoteWork': facts['unresolvedRemoteWork']})
        counterpart_only = case['kind'] == 'app'
        if counterpart_only:
            app_invocations[(sha, case_id)] = _app_invocation(sha, case)
            reservation = {'caseId': case_id, 'identity': identity, 'startedUtc': entry['utc'], 'endedUtc': None,
                           'settled': False, 'unresolvedRemoteWork': None, 'appReceiptPending': True}
            app_reservations[(sha, case_id)] = reservation
            timeline.append(reservation)
        key = f'{sha}:{case_id}' + ('#counterpart' if counterpart_only else '')
        execution, notes = {}, None
        for name in ('execution.json', 'notes.json'):
            path = folder / name
            if path.exists():
                value = json.loads(path.read_text())
                if name == 'execution.json':
                    execution = value
                else:
                    notes = value
            elif name == 'execution.json' or complete:
                problems.append(f'{case_id} invocation lacks {name}')
        if not complete:
            verdict, reasons, claims = 'BLOCKED', ['the executor did not record completion'], {}
        elif counterpart_only:
            counterpart = facts_by_label.get('X')
            responded = bool(counterpart and _clean(counterpart) and _responder(counterpart, 1))
            verdict = 'PASS' if responded else 'FAIL'
            reasons = [] if responded else ['the counterpart responder did not confirm one PONG']
            claims = {'counterpartResponded': responded}
        else:
            verdict, reasons, claims = evaluate_cli_case(case, facts_by_label, plan['context'])
        if verdict == 'PASS' and any(not _has_source_commit(plan['products'].get(k, {}))
                                     for k in _case_products(case) - {'peer'}):
            verdict, reasons = 'FAIL', reasons + ['a product source commit is missing']
        if notes is None:
            if verdict == 'PASS':
                verdict, reasons = 'BLOCKED', reasons + ['execution notes are missing']
        else:
            if notes.get('postRunProductIntegrity') != 'verified':
                verdict, reasons = 'FAIL', reasons + ['product bytes changed during the run']
            if case['base'] == 'C11-cancel' and (notes.get('signal') or {}).get('sent') is not True and verdict == 'PASS':
                verdict, reasons = 'FAIL', reasons + ['no signal was sent to an active responder']
        product_start = next((s for s, _, role in times if role == 'product'), None)
        first_start = min((s for s, _, _ in times if s), default=None, key=lambda s: parse_utc(s, 'startedUtc'))
        ends = [e for _, e, _ in times]
        last_end = None if not ends or None in ends else max(ends, key=lambda e: parse_utc(e, 'endedUtc'))
        verdicts[key] = {'base': case['base'] + ('#counterpart' if counterpart_only else ''), 'caseId': case_id,
                         'counterpart': counterpart_only, 'verdict': verdict, 'reasons': reasons, 'claims': claims,
                         'startBoundary': execution.get('startBoundary'), 'invocationId': invocation_id,
                         'startedUtc': product_start or first_start, 'endedUtc': last_end}
        if not counterpart_only:
            cli_cases[key] = (case, identity)

    def app_verdict_of(plan_sha, case_id=None, base=None, counterpart=False):
        if counterpart:
            found = [verdicts.get(f'{plan_sha}:{case_id}#counterpart')]
            found = [v for v in found if v is not None]
        else:
            found = [v for key, v in verdicts.items() if not v.get('counterpart') and v['base'] == base
                     and _same_product('app', plans[plan_sha]['products'],
                                       plans[key.split(':', 1)[0]]['products'])]
        if not found:
            return None
        best = next((v for v in reversed(found) if v['verdict'] == 'PASS'), found[-1])
        return {**best.get('claims', {}), 'verdict': best['verdict'], 'startedUtc': best.get('startedUtc'),
                'endedUtc': best.get('endedUtc')}

    scoped_receipts = [r for r in receipts if r['planSha256'] in scoped]
    state = {'verdicts': verdicts, 'receipts': scoped_receipts, 'timeline': timeline, 'plans': plans}
    for entry in damaged_receipts:
        sha, case_id = entry.get('planSha256'), entry.get('caseId')
        if not isinstance(sha, str) or sha not in scoped:
            continue
        case = next((c for c in plans[sha]['cases'] if c['id'] == case_id and c['kind'] == 'app'), None)
        if case is None:
            continue
        key = (sha, case_id)
        if key not in app_invocations:
            app_invocations[key] = _app_invocation(sha, case)
            if case['touchesCompanion']:
                timeline.append({'caseId': case_id, 'identity': (sha, entry.get('receiptId')),
                                 'startedUtc': None, 'endedUtc': None, 'settled': False,
                                 'unresolvedRemoteWork': None, 'appReceiptPending': True})
        verdicts[f'{sha}:{case_id}'] = {
            'base': case['base'], 'caseId': case_id, 'kind': 'app', 'verdict': 'UNVERIFIED', 'claims': {},
            'reasons': ['Retained App receipt has no verifiable content or registry identity.'],
            'startedUtc': None, 'endedUtc': None}
    for item in sorted(scoped_receipts, key=lambda r: parse_utc(r['receipt']['startedUtc'], 'startedUtc')):
        key = (item['planSha256'], item['caseId'])
        verdict_key = f'{key[0]}:{key[1]}'
        plan = plans[key[0]]
        receipt = item['receipt']
        case = next((c for c in plan['cases'] if c['id'] == item['caseId']), None)
        if receipt['kind'] in CASE_OBSERVATION_RECEIPTS.values():
            current = verdicts.get(verdict_key)
            ok = item['attachmentsVerified'] and _case_observation_matches(
                receipt, case, plan, started.get(key), current, root, receipt_folder=item['folder'])
            item['verdict'] = 'PASS' if ok else 'UNVERIFIED'
            if current is not None:
                claim = OBSERVATION_CLAIMS[receipt['kind']]
                # The RF-only original can sort after its supplement by observation time.
                current['claims'][claim] = ok or current['claims'].get(claim, False)
            continue
        is_app = receipt['kind'] == 'app'
        reservation = app_reservations.get(key) if is_app else None
        app_mismatch = None
        if is_app and not _app_receipt_in_scope(receipt, plan):
            app_mismatch = 'App receipt does not match the planned deployment.'
        elif reservation is not None and not _app_receipt_observes_reservation(
                receipt, plan, case, reservation['startedUtc']):
            app_mismatch = (_app_target_mismatch(receipt['body'], plan['context']['target'])
                            or 'App receipt did not establish the reserved run.')
        if app_mismatch is not None:
            item['verdict'] = 'UNVERIFIED'
            verdicts.setdefault(verdict_key, {
                'base': case['base'], 'caseId': case['id'], 'kind': 'app', 'verdict': 'UNVERIFIED', 'claims': {},
                'reasons': [app_mismatch],
                'startedUtc': receipt['startedUtc'], 'endedUtc': receipt['endedUtc']})
            continue
        verdict, reasons, claims = evaluate_receipt(
            case or {'base': 'quiescence'}, receipt, plan, lambda **lookup: app_verdict_of(item['planSha256'], **lookup))
        touches = bool(case and case['touchesCompanion'])
        confirmed_failures = []
        if receipt['touchesCompanion'] is not touches:
            confirmed_failures.append('touchesCompanion differs from the case definition')
        unresolved = receipt['unresolvedRemoteWork'] if item['attachmentsVerified'] else None
        settled = unresolved is False
        if is_app:
            if item['appIntegrity'] == 'changed':
                confirmed_failures.append('App bundle inventory was not independently verified at ingest')
            elif item['appIntegrity'] != 'verified':
                explanation = {
                    'unavailable': 'The App bundle inventory could not be measured at ingest.',
                    'unbound': 'The legacy App inventory record is unbound to its receipt registry entry.',
                }.get(item['appIntegrity'], 'The retained App inventory record is missing, malformed or mismatched.')
                verdict, reasons = 'UNVERIFIED', reasons + [explanation]
            if not _independent(receipt) and verdict == 'PASS':
                verdict, reasons = 'UNVERIFIED', reasons + ['App observations need a controlled observation source']
            limit = APP_SEND_LIMITS[case['base']]
            sends = receipt['body'].get('appSends')
            known = sends if type(sends) is int and sends >= 0 else None
            if known is not None and known > limit:
                confirmed_failures.append('App sends exceed the case allocation')
            start = parse_utc(receipt['startedUtc'], 'startedUtc')
            app_invocations[key] = _app_invocation(key[0], case, known)
            # App runs are operator driven; apply the executor's start gate afterward.
            boundary, gate_reasons = gate(case, start, state, plan=plan,
                                          invocation=reservation['identity'] if reservation else None)
            claims['startBoundary'] = boundary
            # The App receipt describes its own work. An invalid start does not settle preceding work.
            settled = settled and not gate_reasons
            if reservation is not None and item['attachmentsVerified']:
                reservation.update(endedUtc=receipt['endedUtc'], settled=settled,
                                   unresolvedRemoteWork=unresolved, appReceiptPending=False)
            if gate_reasons:
                reasons += gate_reasons
                if verdict == 'PASS':
                    verdict = 'UNCONFIRMED'
        if not item['attachmentsVerified']:
            verdict, reasons = 'UNVERIFIED', reasons + ['retained receipt attachments are incomplete or changed']
        # Apply failures established by intact evidence after the proof checks.
        if confirmed_failures:
            verdict, reasons = 'FAIL', reasons + confirmed_failures
        item['verdict'] = verdict
        verdicts[verdict_key] = {
            'base': case['base'] if case else 'quiescence', 'caseId': item['caseId'], 'kind': receipt['kind'],
            'verdict': verdict, 'reasons': reasons, 'claims': claims,
            'startedUtc': receipt['startedUtc'], 'endedUtc': receipt['endedUtc']}
        if touches and reservation is None:
            timeline.append({'caseId': item['caseId'], 'identity': (item['planSha256'], item['receiptId']),
                             'startedUtc': receipt['startedUtc'],
                             'endedUtc': receipt['endedUtc'], 'settled': settled, 'unresolvedRemoteWork': unresolved})
    # Re-check every CLI PASS against the complete timeline, including work
    # ingested after the case ran.
    for key, (case, identity) in cli_cases.items():
        value = verdicts[key]
        if value['verdict'] != 'PASS':
            continue
        if not value.get('startedUtc'):
            value.update(verdict='BLOCKED', reasons=value['reasons'] + ['no product start time'])
            continue
        boundary, gate_reasons = gate(case, parse_utc(value['startedUtc'], 'startedUtc'), state,
                                      invocation=identity, plan=plans[identity[0]])
        value['startBoundary'] = boundary
        if gate_reasons:
            value.update(verdict='UNCONFIRMED', reasons=value['reasons'] + gate_reasons)
            continue
        base, claims = value['base'], value['claims']
        if base == 'C12-fault' and claims.get('faultReceipt') is not True:
            value.update(verdict='UNVERIFIED', reasons=['no matching independent fault receipt'])
        if base == 'C10-response-timeout' and claims.get('responseBudgetReceipt') is not True:
            value.update(verdict='UNVERIFIED', reasons=['no matching independent send deferral receipt'])
        if base in ('C3-send', 'C5-listen') and claims.get('exactBytes') is not True:
            if claims.get('rawRfReceipt') is True:
                direction = 'rfForward' if base == 'C3-send' else 'rfReturn'
                claims.update({direction: True, 'exactBytes': True})
            else:
                claims.update(rawRfReceipt=False)
                value.update(verdict='UNVERIFIED', reasons=['no matching independent raw RF receipt'])
    timeline.sort(key=lambda t: parse_utc(t['startedUtc'], 'startedUtc') if t['startedUtc'] else
                  datetime.datetime.min.replace(tzinfo=datetime.timezone.utc))
    invocations.extend(app_invocations.values())
    return {'problems': problems, 'verdicts': verdicts, 'invocations': invocations, 'timeline': timeline,
            'receipts': scoped_receipts, 'plans': plans, 'digest': digest}


# Summary -----------------------------------------------------------------------------

LEDGER_BASELINE = {
    'deploymentIdentity': ['HISTORICAL_OBSERVATION'], 'endpointAccess': ['HISTORICAL_OBSERVATION', 'UNKNOWN'],
    'binaryStreamProtocol': ['SOURCE_REVIEWED', 'HISTORICAL_OBSERVATION'],
    'binaryCapability': ['SOURCE_REVIEWED', 'HISTORICAL_OBSERVATION'],
    'bridgeSender': ['SOURCE_REVIEWED', 'HISTORICAL_OBSERVATION', 'UNKNOWN'],
    'clientSlot': ['SOURCE_REVIEWED', 'HISTORICAL_OBSERVATION'], 'inbox': ['SOURCE_REVIEWED', 'HISTORICAL_OBSERVATION'],
    'crossInterfaceOwnership': ['SOURCE_REVIEWED', 'UNKNOWN'], 'replyIsolation': ['SOURCE_REVIEWED'],
    'delayAndClose': ['HISTORICAL_OBSERVATION'], 'rfTopology': ['HISTORICAL_OBSERVATION', 'UNKNOWN'],
    'qualificationConclusion': ['PENDING_VERIFICATION'],
}


def summarize(root, plan_paths):
    extra = [load_plan(path) for path in plan_paths]
    state = evaluate_evidence(root, extra_plans=extra)
    primary = extra[0][0]
    product_requirements = {f"{sha}:{case['id']}": _case_products(case)
                            for sha, plan in state['plans'].items() for case in plan['cases']}
    matching = set()
    by_base = {}
    for key, value in state['verdicts'].items():
        if value.get('counterpart'):
            continue
        products = state['plans'][key.split(':', 1)[0]]['products']
        if any(not _same_product(kind, products, primary['products'])
               for kind in product_requirements.get(key, ())):
            continue
        matching.add(key)
        by_base.setdefault(value['base'], []).append(value)

    def passed(base):
        return any(v['verdict'] == 'PASS' for v in by_base.get(base, []))

    def claim(base, name, *, local=False):
        return any(v['claims'].get(name) and (
            v['verdict'] == 'PASS'
            or (local and v['verdict'] == 'UNVERIFIED' and v['claims'].get('rawRfReceipt') is False))
                   for v in by_base.get(base, []))
    # A case ID can appear in several plans (revisions and retests). Evidence
    # always wins over a placeholder, and every evaluated attempt is kept.
    cases, placeholders = {}, {}
    for plan, sha in extra:
        for case in plan['cases']:
            key = f'{sha}:{case["id"]}'
            attempt = state['verdicts'].get(key)
            if attempt is not None:
                attempts = cases.setdefault(case['id'], {'attempts': []})['attempts']
                attempts.append({**attempt, 'planSha256': sha})
            elif not case['ready']:
                placeholders.setdefault(case['id'], {'verdict': 'BLOCKED',
                                                     'reasons': ['missing: ' + ', '.join(case['missing'])]})
            elif case['kind'] == 'local':
                placeholders.setdefault(case['id'], {'verdict': 'PASS', 'reasons': ['reused 2B.2-2B.4 local evidence'],
                                                     'scope': 'local isolation only; no deployment claim'})
            else:
                placeholders.setdefault(case['id'], {'verdict': 'NOT_RUN', 'reasons': []})
    for case_id, value in cases.items():
        attempts = [a for a in value['attempts'] if f"{a['planSha256']}:{case_id}" in matching]
        if not attempts:
            value.update(verdict='UNVERIFIED', reasons=['no attempt matches the selected product build'])
            continue
        contaminated = [a for a in attempts if _ownership_contaminated(a)]
        passing = [a for a in attempts if a['verdict'] == 'PASS']
        selected = (contaminated or passing or attempts)[-1]
        value.update(verdict=selected['verdict'], reasons=selected['reasons'])
    for case_id, value in placeholders.items():
        cases.setdefault(case_id, value)
    exclusive = passed('G1-exclusive-start')
    ownership_bases = {n: f'O{n}-{name}' for n, name in (
        (1, 'running-command'), (2, 'queued-reply'), (3, 'check-then-diagnostic'),
        (4, 'manual-retry'), (5, 'cross-interface'))}
    ownership = {}
    for number, base in ownership_bases.items():
        attempts = by_base.get(base, [])
        ownership[number] = (['UNCONFIRMED'] if any(_ownership_contaminated(v) for v in attempts)
                             else [v['verdict'] for v in attempts])
    scope = {n: [v['claims'].get('ownershipScope') for v in by_base.get(ownership_bases[n], [])
                 if v['verdict'] == 'PASS'] for n in (1, 2, 4)}

    def workflow(ok, constrained=False, evidence=()):
        if ok:
            return {'status': 'QUALIFIED_CONSTRAINED' if constrained else 'QUALIFIED', 'evidence': list(evidence)}
        failed = any(v['verdict'] in ('FAIL', 'UNCONFIRMED') for base in evidence for v in by_base.get(base, []))
        return {'status': 'NOT_QUALIFIED' if failed else 'UNVERIFIED', 'evidence': list(evidence)}
    replacement_ok = all('PASS' in ownership[n] for n in (1, 2))
    replacement_constrained = replacement_ok and any(s != 'reply-isolation' for n in (1, 2) for s in scope[n])
    workflows = {
        'exclusiveInitialStart': workflow(exclusive and passed('C1-info'), evidence=('G1-exclusive-start', 'C1-info')),
        'sequentialCheckToDiagnostic': workflow('PASS' in ownership[3] and passed('A2-app-diagnostic'),
                                                evidence=('O3-check-then-diagnostic', 'A2-app-diagnostic')),
        'replacement': workflow(replacement_ok, replacement_constrained,
                                evidence=('O1-running-command', 'O2-queued-reply')),
        'manualRetryAfterTimeout': workflow('PASS' in ownership[4], any(s != 'reply-isolation' for s in scope[4]),
                                            evidence=('O4-manual-retry',)),
        'crossInterface': workflow('PASS' in ownership[5], evidence=('O5-cross-interface',)),
        'cliInfo': workflow(passed('C1-info'), evidence=('C1-info',)),
        'cliWatch': workflow(passed('C2-watch'), evidence=('C2-watch',)),
        'cliSend': workflow(passed('C3-send'), evidence=('C3-send',)),
        'cliControlledErr': workflow(passed('C4-send-err'), evidence=('C4-send-err',)),
        'cliListen': workflow(passed('C5-listen'), evidence=('C5-listen',)),
        'cliPing': workflow(passed('C6-ping') and passed('C8-ping-boundary'), evidence=('C6-ping', 'C8-ping-boundary')),
        'cliRespond': workflow(passed('C7-respond'), evidence=('C7-respond',)),
        'cliRecorded': workflow(passed('C9-ping-recorded'), evidence=('C9-ping-recorded',)),
        'cliResponseBudget': workflow(passed('C10-response-timeout'), evidence=('C10-response-timeout',)),
        'cliCancel': workflow(passed('C11-cancel'), evidence=('C11-cancel',)),
        'faultBoundary': workflow(passed('C12-fault'), evidence=('C12-fault',)),
        'appCheck': workflow(passed('A1-app-check'), evidence=('A1-app-check',)),
        'appDiagnosticAndHistory': workflow(passed('A2-app-diagnostic'), evidence=('A2-app-diagnostic',)),
        'appCancel': workflow(passed('A3-app-cancel'), evidence=('A3-app-cancel',)),
        'appQuitAndReopen': workflow(passed('A4-app-quit'), evidence=('A4-app-quit',)),
    }
    rf_bases = ('C3-send', 'C5-listen', 'C6-ping', 'C7-respond', 'C8-ping-boundary', 'C9-ping-recorded')
    reception_bases = rf_bases + ('C11-cancel',)
    capability = {
        '0x3E+OK': claim('C3-send', '0x3E+OK', local=True), 'ERR': passed('C4-send-err'),
        '0x1B': claim('C5-listen', '0x1B', local=True),
        '0x0A-empty': any(claim(b, '0x0A-empty') for b in reception_bases),
        '0x83': any(claim(b, '0x83') for b in reception_bases + ('C2-watch',)),
    }
    metadata = {}
    for value in by_base.get('G0-metadata', []):
        if value['verdict'] == 'PASS':
            metadata.update(value['claims'].get('metadata', {}))

    def ledger(name, metadata_key=None, behavior=False, metadata_completes=False):
        # Baseline facts stay. Metadata never upgrades itself into behavior.
        status = list(LEDGER_BASELINE[name])
        current = bool(metadata_key) and metadata.get(metadata_key) == 'CURRENT_METADATA_VERIFIED'
        if current:
            status.append('CURRENT_METADATA_VERIFIED')
        if behavior:
            status.append('CURRENT_BEHAVIOR_VERIFIED')
        elif not (current and metadata_completes):
            status.append('PENDING_VERIFICATION')
        return status
    rf_ok = any(passed(b) for b in rf_bases)
    reply_isolation = ('PASS' in ownership[3]
                       and all('PASS' in ownership[n] and 'reply-isolation' in scope[n] for n in (1, 2, 4)))
    ledger_status = {
        'deploymentIdentity': ledger('deploymentIdentity', 'deploymentIdentity', metadata_completes=True),
        'endpointAccess': ledger('endpointAccess', 'endpointAccess', passed('C1-info')),
        'binaryStreamProtocol': ledger('binaryStreamProtocol', None, passed('C1-info')),
        'binaryCapability': ledger('binaryCapability', None, all(capability.values())),
        'bridgeSender': ledger('bridgeSender', 'bridgeSender', metadata.get('bridgeSender') == 'CURRENT_METADATA_VERIFIED' and rf_ok),
        'clientSlot': ledger('clientSlot', 'clientSlot', 'PASS' in ownership[1]),
        'inbox': ledger('inbox', 'inbox', 'PASS' in ownership[5] and passed('C5-listen')),
        'crossInterfaceOwnership': ledger('crossInterfaceOwnership', 'interfaces', 'PASS' in ownership[5]),
        'replyIsolation': ledger('replyIsolation', None, reply_isolation),
        'delayAndClose': ledger('delayAndClose', 'idleAndDutyCycle', passed('C10-response-timeout') and passed('C12-fault')),
        'rfTopology': ledger('rfTopology', 'rfTopology', metadata.get('rfTopology') == 'CURRENT_METADATA_VERIFIED' and rf_ok),
    }
    known = sum(i['sendKnown'] or 0 for i in state['invocations'])
    upper = sum(i['sendUpperBound'] for i in state['invocations'])
    summary = {'format': SUMMARY_FORMAT, 'formatVersion': FORMAT_VERSION, 'generatedUtc': utc(),
               'networkAccess': False, 'integrity': {'ok': not state['problems'], 'problems': state['problems']},
               'deployment': {'alias': primary['context']['target']['alias'],
                              'deploymentDigest': primary['context']['deploymentDigest'],
                              'planStatus': primary['status']},
               'products': {k: {'sourceCommit': v.get('sourceCommit'), 'inventorySha256': v.get('inventorySha256')}
                            for k, v in primary['products'].items() if k in ('cli', 'app')},
               'cases': cases, 'workflows': workflows, 'binaryCapability': capability, 'ledger': ledger_status,
               'boundaries': [{'caseId': v['caseId'], 'verdict': v['verdict'], 'reasons': v['reasons']}
                              for v in state['verdicts'].values() if v['base'] == 'quiescence'],
               'applicationSends': {'known': known, 'upperBound': upper,
                                    'allKnown': all(i['sendKnown'] is not None for i in state['invocations'])}}
    if state['problems']:
        for item in workflows.values():
            if item['status'].startswith('QUALIFIED'):
                item['status'] = 'UNVERIFIED'
        summary['note'] = 'Evidence integrity failed; no workflow is qualified until it is reconciled.'
    target = primary['context']['target']
    public = json.dumps(summary)
    if any(_mentions_host(public, host) for host in (target['host'], target.get('resolvedAddress')) if host):
        raise AcceptanceError('Summary would expose the private endpoint.')
    return summary


# CLI ---------------------------------------------------------------------------------

def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='command', required=True)
    p = sub.add_parser('prepare', help='Offline: build a reviewable plan from a private input file.')
    p.add_argument('--input', type=Path, required=True)
    p.add_argument('--output', type=Path, required=True)
    p = sub.add_parser('validate', help='Offline: re-check a plan and report each case.')
    p.add_argument('--plan', type=Path, required=True)
    p.add_argument('--case')
    p = sub.add_parser('retest', help='Offline: derive a one-case plan with fresh identifiers.')
    p.add_argument('--plan', type=Path, required=True)
    p.add_argument('--case', required=True)
    p.add_argument('--output', type=Path, required=True)
    p.add_argument('--reason', required=True)
    p = sub.add_parser('resolve', help='Network preflight: resolve a DNS target from this host.')
    p.add_argument('--plan', type=Path, required=True)
    p.add_argument('--evidence', type=Path, required=True)
    p = sub.add_parser('execute', help='Run one authorized CLI case (or an App case counterpart).')
    p.add_argument('--plan', type=Path, required=True)
    p.add_argument('--case', required=True)
    p.add_argument('--evidence', type=Path, required=True)
    p.add_argument('--authorization', type=Path, required=True)
    p.add_argument('--role', choices=['counterpart'])
    p = sub.add_parser('ingest', help='Offline: register an operator, server or App receipt.')
    p.add_argument('--plan', type=Path, required=True)
    p.add_argument('--case', required=True)
    p.add_argument('--evidence', type=Path, required=True)
    p.add_argument('--receipt', type=Path, required=True)
    p = sub.add_parser('summarize', help='Offline: evaluate retained evidence.')
    p.add_argument('--evidence', type=Path, required=True)
    p.add_argument('--plan', type=Path, action='append', required=True)
    p.add_argument('--output', type=Path)
    args = parser.parse_args(argv)
    try:
        if args.command == 'prepare':
            print(prepare(args.input, args.output))
        elif args.command == 'validate':
            plan, sha = load_plan(args.plan)
            report = validate_plan(plan, args.case)
            print(json.dumps({'validated': True, 'networkAccess': False, 'planSha256': sha,
                              'planStatus': plan['status'], 'maximumApplicationSends': plan['maximumApplicationSends'],
                              'cases': report}, indent=2))
        elif args.command == 'retest':
            print(retest(args.plan, args.case, args.output, args.reason))
        elif args.command == 'resolve':
            result = resolve(args.plan, args.evidence)
            print(json.dumps({key: value for key, value in result.items() if key != 'address'}))
        elif args.command == 'execute':
            return execute(args.plan, args.case, args.evidence, args.authorization, args.role)
        elif args.command == 'ingest':
            print(ingest(args.plan, args.case, args.evidence, args.receipt))
        elif args.command == 'summarize':
            summary = summarize(args.evidence, args.plan)
            text = json.dumps(summary, indent=2, sort_keys=True) + '\n'
            if args.output:
                args.output.write_text(text)
            print(text, end='')
            return 0 if summary['integrity']['ok'] else 1
    except Exception as error:  # Safe single-line diagnosis at the process boundary.
        print(f'Error: {type(error).__name__}: {error}', file=sys.stderr)
        return 2
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
