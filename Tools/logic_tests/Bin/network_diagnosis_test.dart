import '../lib/network_diagnosis.dart';
import 'harness.dart';

// "the helper did not answer in 10s" told the owner nothing. The phone can say why: it knows its
// own address and the laptop's, and whether those can possibly meet.
Future<void> run(Harness h) async {
  h.group('Network: which addresses are home networks');
  h.t('10.x is private', NetworkDiagnosis.isPrivate('10.1.2.3'));
  h.t('172.16 is private', NetworkDiagnosis.isPrivate('172.16.0.9'));
  h.t('172.31 is private', NetworkDiagnosis.isPrivate('172.31.255.1'));
  h.t('172.32 is not private', !NetworkDiagnosis.isPrivate('172.32.0.1'));
  h.t('192.168 is private', NetworkDiagnosis.isPrivate('192.168.0.33'));
  h.t('8.8.8.8 is not private', !NetworkDiagnosis.isPrivate('8.8.8.8'));
  h.t('junk is not private', !NetworkDiagnosis.isPrivate('not-an-ip'));
  h.t('100.64 is carrier grade', NetworkDiagnosis.isCarrierGrade('100.64.1.1'));
  h.t('100.127 is carrier grade', NetworkDiagnosis.isCarrierGrade('100.127.255.1'));
  h.t('100.128 is not carrier grade', !NetworkDiagnosis.isCarrierGrade('100.128.0.1'));
  h.t('a home address is not carrier grade', !NetworkDiagnosis.isCarrierGrade('192.168.0.44'));
  h.t('localhost is loopback', NetworkDiagnosis.isLoopback('localhost'));
  h.t('127.0.0.1 is loopback', NetworkDiagnosis.isLoopback('127.0.0.1'));
  h.t('a lan address is not loopback', !NetworkDiagnosis.isLoopback('192.168.0.33'));
  h.t('the subnet is the first three parts', NetworkDiagnosis.subnet('192.168.0.33') == '192.168.0',
      NetworkDiagnosis.subnet('192.168.0.33'));

  h.group('Network: the same network, so it is the helper');
  final same = NetworkDiagnosis.judge(host: '192.168.0.33', phone: ['192.168.0.44']);
  h.t('it says same network', same.cause.contains('same network'), same.cause);
  h.t('it blames the helper or firewall', same.action.contains('windows_helper.py'), same.action);
  h.t('it is not hopeless', !same.hopeless);
  h.t('the phone address is quoted', same.cause.contains('192.168.0.44'), same.cause);

  h.group('Network: the phone is on mobile data (the owner at 14:41)');
  final mobile = NetworkDiagnosis.judge(host: '192.168.0.33', phone: ['100.80.12.9']);
  h.t('it names mobile data', mobile.cause.contains('mobile data'), mobile.cause);
  h.t('it says the laptop cannot be reached from there', mobile.cause.contains('cannot reach'), mobile.cause);
  h.t('it tells him to join the wifi', mobile.action.contains('Wi-Fi'), mobile.action);
  h.t('it is hopeless, so no amount of retrying helps', mobile.hopeless);
  h.t('no phone address at all is also hopeless',
      NetworkDiagnosis.judge(host: '192.168.0.33', phone: const []).hopeless);

  h.group('Network: two different home networks');
  final other = NetworkDiagnosis.judge(host: '192.168.0.33', phone: ['192.168.1.44']);
  h.t('it says they are on different networks', other.cause.contains('different networks'), other.cause);
  h.t('both subnets are quoted', other.cause.contains('192.168.1') && other.cause.contains('192.168.0'), other.cause);
  h.t('it suggests the wrong wifi', other.action.contains('same one'), other.action);
  h.t('but a patient retry might still work', !other.hopeless);

  h.group('Network: addresses that cannot be the laptop');
  final loop = NetworkDiagnosis.judge(host: '127.0.0.1', phone: ['192.168.0.44']);
  h.t('loopback is the phone itself', loop.cause.contains('phone itself'), loop.cause);
  h.t('and is told to use the printed address', loop.action.contains('printed'), loop.action);
  final publicHost = NetworkDiagnosis.judge(host: '8.8.8.8', phone: ['192.168.0.44']);
  h.t('a public address is not the laptop', publicHost.cause.contains('not a home network address'), publicHost.cause);

  h.group('Network: a 10.x network works too');
  final ten = NetworkDiagnosis.judge(host: '10.0.0.5', phone: ['10.0.0.9']);
  h.t('a 10.x laptop and phone are on the same network', ten.cause.contains('same network'), ten.cause);
  final tenOther = NetworkDiagnosis.judge(host: '10.0.1.5', phone: ['10.0.0.9']);
  h.t('a 10.x on another subnet is a different network', tenOther.cause.contains('different networks'), tenOther.cause);
}
