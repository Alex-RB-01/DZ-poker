import 'package:flutter_test/flutter_test.dart';
import 'package:poker_app/engine/game.dart';

PokerAction _safe(GameState g, int seat) {
  final legal = g.legalActions(seat);
  if (legal.canCheck) return const PokerAction('check');
  final chips = g.players[seat].chips;
  if (legal.callAmount > 0 && legal.callAmount <= chips ~/ 4) return PokerAction('call');
  if (legal.callAmount == 0) return const PokerAction('call');
  return const PokerAction('fold');
}

void main() {
  for (final n in [3, 4, 5, 6]) {
    test('引擎 $n 人局：多手下注轮不卡死', () {
      final g = GameState(config: GameConfig(startingChips: 5000));
      final seeds = [for (var i = 0; i < n; i++) PlayerSeed('P$i')];
      g.newGame(seeds);
      g.startHand();
      var hands = 0;
      var guardTotal = 0;
      while (!g.gameOver && hands < 30 && guardTotal++ < 50000) {
        if (g.handOver) {
          g.startHand();
          hands++;
          continue;
        }
        if (g.toAct < 0) {
          fail('$n 人局 toAct<0 但 handOver=false，卡死！hand=${g.handNumber} street=${g.street}');
        }
        final a = _safe(g, g.toAct);
        final ok = g.act(g.toAct, a);
        if (!ok) {
          fail('$n 人局 act 被拒绝！seat=${g.toAct} action=${a.type} hand=${g.handNumber} street=${g.street}');
        }
      }
      expect(hands, greaterThan(0));
    });
  }
}
