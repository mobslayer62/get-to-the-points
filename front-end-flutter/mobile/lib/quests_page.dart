import 'package:flutter/material.dart';

import 'api_service.dart';
import 'gacha_page.dart';
import 'login_page.dart';
import 'main.dart';

/// Daily and weekly quests. Which quests a player gets, their progress and
/// their rewards all come from the server (backend/Database/quests.py).
class QuestsPage extends StatefulWidget {
  const QuestsPage({super.key});

  @override
  State<QuestsPage> createState() => _QuestsPageState();
}

class _QuestsPageState extends State<QuestsPage> {
  Map<String, dynamic>? _data;
  String? _error;
  final Set<String> _claiming = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final data = await ApiService.getQuests();
      if (!mounted) return;
      setState(() {
        _data = data;
        _error = null;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.statusCode == 401) {
        goToLoginScreen(context);
        return;
      }
      setState(() => _error = e.message);
    }
  }

  Future<void> _claim(String questId) async {
    setState(() => _claiming.add(questId));
    try {
      final res = await ApiService.claimQuest(questId);
      if (!mounted) return;
      setState(() => _data = res['quests'] as Map<String, dynamic>);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            '+${res['awarded']} points! You now have ${res['total_points']}.'),
      ));
    } on ApiException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
      _load();
    } finally {
      if (mounted) setState(() => _claiming.remove(questId));
    }
  }

  /// Unfinished quests take the player to where they can work on them.
  Future<void> _goTo(String kind) async {
    final page = kind == 'capture' ? const GachaPage() : const LocationPage();
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    if (mounted) _load();
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final claimable = data?['claimable'] as int? ?? 0;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Quests'),
          bottom: TabBar(tabs: [
            _tab('Daily', data?['daily']),
            _tab('Weekly', data?['weekly']),
          ]),
        ),
        body: data == null
            ? Center(
                child: _error == null
                    ? const CircularProgressIndicator()
                    : Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!, textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            FilledButton(
                                onPressed: _load, child: const Text('Retry')),
                          ],
                        ),
                      ),
              )
            : Column(
                children: [
                  if (claimable > 0)
                    Container(
                      width: double.infinity,
                      color: Theme.of(context).colorScheme.secondaryContainer,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 10),
                      child: Row(children: [
                        const Icon(Icons.redeem, color: Colors.amber),
                        const SizedBox(width: 8),
                        Text(claimable == 1
                            ? '1 reward is ready to claim.'
                            : '$claimable rewards are ready to claim.'),
                      ]),
                    ),
                  Expanded(
                    child: TabBarView(children: [
                      _periodList(data['daily'] as Map<String, dynamic>, 'day'),
                      _periodList(
                          data['weekly'] as Map<String, dynamic>, 'week'),
                    ]),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _tab(String label, dynamic period) {
    var ready = 0;
    if (period is Map<String, dynamic>) {
      final all = [...period['quests'] as List<dynamic>, period['bonus']];
      ready = all.where((q) => q['completed'] == true && q['claimed'] != true).length;
    }
    return Tab(
      child: Badge(
        isLabelVisible: ready > 0,
        label: Text('$ready'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(label),
        ),
      ),
    );
  }

  Widget _periodList(Map<String, dynamic> period, String unit) {
    final quests = (period['quests'] as List<dynamic>).cast<Map<String, dynamic>>();
    final bonus = period['bonus'] as Map<String, dynamic>;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Row(
            children: [
              Icon(Icons.schedule,
                  size: 16,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(width: 4),
              Text(
                'New quests in ${_timeLeft(period['resets_at'] as String)}',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _BonusCard(
            bonus: bonus,
            claiming: _claiming.contains(bonus['id']),
            onClaim: () => _claim(bonus['id'] as String),
          ),
          const SizedBox(height: 8),
          for (final quest in quests)
            _QuestCard(
              quest: quest,
              claiming: _claiming.contains(quest['id']),
              onClaim: () => _claim(quest['id'] as String),
              onGo: () => _goTo(quest['kind'] as String),
            ),
        ],
      ),
    );
  }

  static String _timeLeft(String resetsAt) {
    final end = DateTime.tryParse(resetsAt);
    if (end == null) return '...';
    final left = end.difference(DateTime.now());
    if (left.isNegative) return 'a moment (pull to refresh)';
    if (left.inDays >= 1) return '${left.inDays}d ${left.inHours % 24}h';
    if (left.inHours >= 1) return '${left.inHours}h ${left.inMinutes % 60}m';
    return '${left.inMinutes.clamp(1, 59)}m';
  }
}

IconData _kindIcon(String kind) {
  switch (kind) {
    case 'walk':
      return Icons.directions_walk;
    case 'run':
      return Icons.directions_run;
    case 'capture':
      return Icons.camera_alt;
  }
  return Icons.flag;
}

Color _kindColor(String kind) {
  switch (kind) {
    case 'walk':
      return Colors.green;
    case 'run':
      return Colors.deepOrange;
    case 'capture':
      return Colors.purple;
  }
  return Colors.blueGrey;
}

class _RewardButton extends StatelessWidget {
  final Map<String, dynamic> quest;
  final bool claiming;
  final VoidCallback onClaim;
  final VoidCallback? onGo;

  const _RewardButton({
    required this.quest,
    required this.claiming,
    required this.onClaim,
    this.onGo,
  });

  @override
  Widget build(BuildContext context) {
    final reward = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.stars, size: 18, color: Colors.amber),
        const SizedBox(width: 4),
        Text('${quest['reward']}',
            style: const TextStyle(fontWeight: FontWeight.bold)),
      ],
    );

    if (quest['claimed'] == true) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.check_circle, color: Colors.green),
          Text('Claimed',
              style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant)),
        ],
      );
    }
    if (quest['completed'] == true) {
      return FilledButton(
        onPressed: claiming ? null : onClaim,
        child: claiming
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2))
            : Row(mainAxisSize: MainAxisSize.min, children: [
                const Text('Claim '),
                Text('+${quest['reward']}'),
              ]),
      );
    }
    if (onGo != null) {
      return OutlinedButton(onPressed: onGo, child: reward);
    }
    return reward;
  }
}

class _QuestCard extends StatelessWidget {
  final Map<String, dynamic> quest;
  final bool claiming;
  final VoidCallback onClaim;
  final VoidCallback onGo;

  const _QuestCard({
    required this.quest,
    required this.claiming,
    required this.onClaim,
    required this.onGo,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final kind = quest['kind'] as String;
    final claimed = quest['claimed'] == true;
    final fraction = (quest['fraction'] as num).toDouble().clamp(0.0, 1.0);

    return Opacity(
      opacity: claimed ? 0.6 : 1,
      child: Card(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: colors.outlineVariant),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              CircleAvatar(
                backgroundColor: _kindColor(kind).withValues(alpha: 0.15),
                child: Icon(_kindIcon(kind), color: _kindColor(kind)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(quest['title'] as String,
                        style: const TextStyle(
                            fontSize: 16, fontWeight: FontWeight.bold)),
                    Text(quest['description'] as String,
                        style: TextStyle(color: colors.onSurfaceVariant)),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: fraction,
                        minHeight: 6,
                        color: _kindColor(kind),
                        backgroundColor:
                            _kindColor(kind).withValues(alpha: 0.15),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(quest['progress_label'] as String,
                        style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              _RewardButton(
                quest: quest,
                claiming: claiming,
                onClaim: onClaim,
                onGo: onGo,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BonusCard extends StatelessWidget {
  final Map<String, dynamic> bonus;
  final bool claiming;
  final VoidCallback onClaim;

  const _BonusCard({
    required this.bonus,
    required this.claiming,
    required this.onClaim,
  });

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fraction = (bonus['fraction'] as num).toDouble().clamp(0.0, 1.0);
    return Card(
      color: colors.primaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const Icon(Icons.emoji_events, size: 36, color: Colors.amber),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(bonus['title'] as String,
                      style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: colors.onPrimaryContainer)),
                  const SizedBox(height: 6),
                  LinearProgressIndicator(value: fraction, minHeight: 6),
                  const SizedBox(height: 4),
                  Text('${bonus['progress_label']} quests done',
                      style: TextStyle(
                          fontSize: 12, color: colors.onPrimaryContainer)),
                ],
              ),
            ),
            const SizedBox(width: 12),
            _RewardButton(quest: bonus, claiming: claiming, onClaim: onClaim),
          ],
        ),
      ),
    );
  }
}
