/// 6 人联机全链路集成测试：房主 + 5 个真实客人。
/// 验证：6 客户端座位分配、快照同步、轮流下注多手不卡死（用户验收要求「6人以内正常操作」）。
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

PokerAction _safeAction(GameState g, int seat) {
  final legal = g.legalActions(seat);
  if (legal.canCheck) return const PokerAction('check');
  final chips = g.players[seat].chips;
  if (legal.callAmount > 0 && legal.callAmount <= chips ~/ 4) {
    return PokerAction('call');
  }
  if (legal.callAmount == 0) return const PokerAction('call');
  return const PokerAction('fold');
}

void main() {
  test('6人联机：房主+5客人，座位分配+轮流下注多手不卡死', () async {
    const nClients = 5;
    final host = GameController.host(myName: 'Host', config: GameConfig());
    addTearDown(host.dispose);
    await host.initHost();

    final sessions = <ClientSession>[];
    final controllers = <GameController>[];
    for (var i = 0; i < nClients; i++) {
      final idx = i;
      GameController? c;
      final s = ClientSession(
        myName: 'P${idx + 1}',
        onMessage: (m) => c?.onClientMessage(m),
        onChanged: () {},
      );
      sessions.add(s);
      addTearDown(s.stop);
      await s.start();
      // 避免并发 join 竞争
      await Future.delayed(const Duration(milliseconds: 120));
      await s.join('127.0.0.1', LanTransport.tcpPort, 'P${idx + 1}');
      c = GameController.client(myName: 'P${idx + 1}', session: s);
      controllers.add(c);
    }

    await waitFor(() => host.hostSession!.pendingClients.length == nClients,
        what: 'host received $nClients hellos '
            '(got ${host.hostSession!.pendingClients.length})');

    host.startNetworkGame(aiFill: 0);
    for (final c in controllers) {
      await waitFor(() => c.g.handNumber > 0, what: 'client got snapshot');
    }
    await waitFor(
        () => controllers.every((c) => c.mySeat >= 1 && c.mySeat <= nClients),
        what: 'all seats assigned');

    // 座位唯一且覆盖 1..5
    final seats = controllers.map((c) => c.mySeat).toSet();
    expect(seats.length, nClients, reason: '座位应唯一');
    expect(seats, {1, 2, 3, 4, 5});

    // 房主侧座位映射完整（5 个客人）
    expect(host.peerBySeat.length, nClients, reason: '房主应有 5 个座位映射');

    // 打多手，直到 gameOver 或打满 12 手
    var handsPlayed = 0;
    while (!host.g.gameOver && handsPlayed < 12) {
      var guard = 0;
      while (!host.g.handOver && !host.g.gameOver && guard++ < 5000) {
        final act = host.g.toAct;
        if (act < 0) {
          fail('toAct<0 但 handOver=false，卡死！hand=${host.g.handNumber} street=${host.g.street}');
        }
        if (act == 0) {
          host.sendMyAction(_safeAction(host.g, 0));
        } else {
          final c = controllers.firstWhere((cc) => cc.mySeat == act,
              orElse: () => controllers[0]);
          await waitFor(() => c.isMyTurn,
              what: 'seat $act turn (hand ${host.g.handNumber})');
          c.sendMyAction(_safeAction(c.g, act));
        }
        await Future.delayed(const Duration(milliseconds: 5));
      }
      if (host.g.gameOver) break;
      handsPlayed++;
      host.nextHand();
      for (final c in controllers) {
        await waitFor(() => c.g.handNumber == host.g.handNumber,
            what: 'client sync hand ${host.g.handNumber}');
      }
    }

    expect(handsPlayed, greaterThan(0), reason: '应至少完整打完一手');
    expect(host.g.players.length, 6);
    for (final c in controllers) {
      expect(c.g.players.length, 6, reason: '每个客户端应看到 6 人');
    }
  }, timeout: const Timeout(Duration(seconds: 180)));
}
