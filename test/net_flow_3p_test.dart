/// 3 人联机全链路集成测试：复现「第 3 人操作卡死」的 bug。
/// 房主 + 2 个真实客人，轮流按 engine 的 toAct 推进，验证下注轮能完整走完多手。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:poker_app/engine/game.dart';
import 'package:poker_app/net/session.dart';
import 'package:poker_app/net/transport.dart';
import 'package:poker_app/state/controller.dart';

Future<void> waitFor(bool Function() cond,
    {Duration timeout = const Duration(seconds: 8), String what = 'condition'}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) fail('timeout waiting for: $what');
    await Future.delayed(const Duration(milliseconds: 10));
  }
}

PokerAction _safeAction(GameState g, int seat) {
  final legal = g.legalActions(seat);
  if (legal.canCheck) return const PokerAction('check');
  final chips = g.players[seat].chips;
  if (legal.callAmount > 0 && legal.callAmount <= chips ~/ 3) {
    return PokerAction('call');
  }
  if (legal.callAmount == 0) return const PokerAction('call');
  return const PokerAction('fold');
}

void main() {
  test('3人联机：房主+2客人轮流操作，下注轮完整走完多手不卡死', () async {
    // ---- 房主 ----
    final host = GameController.host(myName: 'Host', config: GameConfig());
    addTearDown(host.dispose);
    await host.initHost();

    // ---- 2 个客人 ----
    GameController? c1, c2;
    final cli1 = ClientSession(
      myName: 'P1',
      onMessage: (m) => c1?.onClientMessage(m),
      onChanged: () {},
    );
    final cli2 = ClientSession(
      myName: 'P2',
      onMessage: (m) => c2?.onClientMessage(m),
      onChanged: () {},
    );
    addTearDown(cli1.stop);
    addTearDown(cli2.stop);
    await cli1.start();
    await cli2.start();

    await Future.delayed(const Duration(milliseconds: 500));
    await cli1.join('127.0.0.1', LanTransport.tcpPort, 'P1');
    await cli2.join('127.0.0.1', LanTransport.tcpPort, 'P2');

    await waitFor(() => host.hostSession!.pendingClients.length == 2,
        what: 'host received 2 hellos (got ${host.hostSession!.pendingClients.length})');

    c1 = GameController.client(myName: 'P1', session: cli1);
    c2 = GameController.client(myName: 'P2', session: cli2);

    host.startNetworkGame(aiFill: 0);
    await waitFor(() => c1!.g.handNumber > 0, what: 'c1 got snapshot');
    await waitFor(() => c2!.g.handNumber > 0, what: 'c2 got snapshot');
    await waitFor(() => c1!.mySeat >= 0 && c2!.mySeat >= 0, what: 'seats assigned');

    // 座位映射：房主=0，客人座位 1、2（顺序可能不同，靠 mySeat 判断）
    expect(c1.mySeat != c2.mySeat, isTrue);
    expect({c1.mySeat, c2.mySeat}, {1, 2});

    // 验证房主侧 _seatByPeer 映射完整（peerId -> seat 覆盖所有客人）
    final seatByPeer = host.peerBySeat; // seat -> peerId
    expect(seatByPeer.length, 2, reason: '应有 2 个客人座位映射');
    expect(seatByPeer.containsKey(1), isTrue);
    expect(seatByPeer.containsKey(2), isTrue);

    // 打多手，直到 gameOver 或打满 10 手
    var handsPlayed = 0;
    while (!host.g.gameOver && handsPlayed < 10) {
      var guard = 0;
      // 推进到当前手结束
      while (!host.g.handOver && !host.g.gameOver && guard++ < 2000) {
        final act = host.g.toAct;
        if (act < 0) {
          // 无行动者但未结束：异常，直接失败
          fail('toAct < 0 但 handOver=false，状态卡死。hand=${host.g.handNumber} street=${host.g.street}');
        }
        if (act == 0) {
          host.sendMyAction(_safeAction(host.g, 0));
        } else if (act == c1!.mySeat) {
          // 客人 1 通过其控制器下注（经网络）
          await waitFor(() => c1!.isMyTurn,
              what: 'c1 turn (hand ${host.g.handNumber} seat ${c1.mySeat})');
          c1.sendMyAction(_safeAction(c1.g, c1.mySeat));
        } else if (act == c2!.mySeat) {
          await waitFor(() => c2!.isMyTurn,
              what: 'c2 turn (hand ${host.g.handNumber} seat ${c2.mySeat})');
          c2.sendMyAction(_safeAction(c2.g, c2.mySeat));
        } else {
          fail('未知 toAct=$act');
        }
        await Future.delayed(const Duration(milliseconds: 10));
      }
      if (host.g.gameOver) break;
      handsPlayed++;
      host.nextHand();
      await waitFor(() => c1!.g.handNumber == host.g.handNumber,
          what: 'c1 sync hand ${host.g.handNumber}');
      await waitFor(() => c2!.g.handNumber == host.g.handNumber,
          what: 'c2 sync hand ${host.g.handNumber}');
    }

    expect(handsPlayed, greaterThan(0), reason: '应至少完整打完一手');
    // 客户端与房主状态一致
    expect(c1!.g.handNumber, host.g.handNumber);
    expect(c2!.g.handNumber, host.g.handNumber);
    expect(c1.g.players.length, 3);
  }, timeout: const Timeout(Duration(seconds: 120)));
}
