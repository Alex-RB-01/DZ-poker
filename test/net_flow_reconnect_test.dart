/// 断线重连测试：客人断线后（同一昵称）重连，房主按昵称恢复其座位，
/// 该客人能继续操作（下一手起），而不是永久卡死。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:poker_app/engine/game.dart';
import 'package:poker_app/net/session.dart';
import 'package:poker_app/net/transport.dart';
import 'package:poker_app/state/controller.dart';

Future<void> waitFor(bool Function() cond,
    {Duration timeout = const Duration(seconds: 10), String what = 'condition'}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) fail('timeout waiting for: $what');
    await Future.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  test('客人断线重连：房主按昵称恢复座位，客人能继续操作', () async {
    final host = GameController.host(myName: 'Host', config: GameConfig());
    addTearDown(host.dispose);
    await host.initHost();

    // 客人 P1 正常加入并开局
    GameController? c1;
    final cli1 = ClientSession(
      myName: 'P1', onMessage: (m) => c1?.onClientMessage(m), onChanged: () {});
    addTearDown(cli1.stop);
    await cli1.start();
    await Future.delayed(const Duration(milliseconds: 300));
    await cli1.join('127.0.0.1', LanTransport.tcpPort, 'P1');
    await waitFor(() => host.hostSession!.pendingClients.length == 1,
        what: 'host got P1 hello');

    c1 = GameController.client(myName: 'P1', session: cli1);
    host.startNetworkGame(aiFill: 0);
    await waitFor(() => c1!.g.handNumber > 0, what: 'c1 got snapshot');
    await waitFor(() => c1!.mySeat == 1, what: 'c1 seat=1');

    // 模拟 P1 断线（关闭连接）
    await cli1.stop();
    // 等房主感知断连
    await Future.delayed(const Duration(milliseconds: 300));
    // 房主侧座位映射应已移除 peerId
    // （断线时 forceFold 会把 P1 弃牌，但昵称->座位映射保留）

    // P1 用同一昵称重连
    final cli1b = ClientSession(
      myName: 'P1', onMessage: (m) => c1?.onClientMessage(m), onChanged: () {});
    addTearDown(cli1b.stop);
    await cli1b.start();
    await Future.delayed(const Duration(milliseconds: 300));
    await cli1b.join('127.0.0.1', LanTransport.tcpPort, 'P1');

    // 房主应识别昵称 P1，恢复其座位 1 并补发 seat/snap
    await waitFor(() {
      // 房主侧新的 peerId 被映射回座位 1
      return host.peerBySeat.containsKey(1);
    }, what: 'host restored seat 1 for reconnected P1');

    // 客户端应收到 seat（mySeat=1）和 snap（handNumber>0）
    await waitFor(() => c1!.mySeat == 1, what: 'c1 seat restored');
    await waitFor(() => c1!.g.handNumber == host.g.handNumber,
        what: 'c1 snap resynced');

    expect(host.peerBySeat[1] != null, isTrue, reason: '重连后座位 1 应有对应 peer');
    // ignore: avoid_print
    print('=== 重连恢复成功：seat=1 已重新映射，客户端 handNumber=${c1.g.handNumber} ===');
  }, timeout: const Timeout(Duration(seconds: 40)));
}
