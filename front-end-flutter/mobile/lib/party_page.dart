import 'package:flutter/material.dart';

import 'api_service.dart';
import 'login_page.dart';

/// Party and friends. The rules (party size, who may invite, the bonus) all
/// come from the server (backend/Database/parties.py and friends.py).
class PartyPage extends StatefulWidget {
  const PartyPage({super.key});

  @override
  State<PartyPage> createState() => _PartyPageState();
}

class _PartyPageState extends State<PartyPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);
  final TextEditingController _username = TextEditingController();

  Map<String, dynamic>? _data;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _username.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final data = await ApiService.getSocial();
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
      if (_data != null) _showMessage(e.message);
    }
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Runs one action (invite, accept, ...) and shows the refreshed lists.
  Future<bool> _act(String path, {Map<String, dynamic>? body}) async {
    if (_busy) return false;
    setState(() => _busy = true);
    try {
      final res = await ApiService.socialAction(path, body: body);
      if (!mounted) return true;
      setState(() => _data = res['social'] as Map<String, dynamic>);
      _showMessage(res['message'] as String);
      return true;
    } on ApiException catch (e) {
      if (!mounted) return false;
      if (e.statusCode == 401) {
        goToLoginScreen(context);
        return false;
      }
      _showMessage(e.message);
      _load(); // the lists were probably out of date
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addFriend() async {
    final username = _username.text.trim();
    if (username.isEmpty) return;
    FocusScope.of(context).unfocus();
    final sent = await _act('friends/request/', body: {'username': username});
    if (sent && mounted) _username.clear();
  }

  Future<void> _confirm(String question, String action, String path) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(question),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    );
    if (yes == true && mounted) await _act(path);
  }

  List<Map<String, dynamic>> _list(String key) =>
      (_data![key] as List<dynamic>).cast<Map<String, dynamic>>();

  @override
  Widget build(BuildContext context) {
    final loaded = _data != null;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Party & friends'),
        bottom: TabBar(
          controller: _tabs,
          tabs: [
            _tab('Party', loaded ? _list('invites').length : 0),
            _tab('Friends', loaded ? _list('incoming').length : 0),
          ],
        ),
      ),
      body: SafeArea(
        top: false,
        child: !loaded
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
            : TabBarView(
                controller: _tabs,
                children: [_partyTab(), _friendsTab()],
              ),
      ),
    );
  }

  Widget _tab(String label, int waiting) {
    return Tab(
      child: Badge(
        isLabelVisible: waiting > 0,
        label: Text('$waiting'),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Text(label),
        ),
      ),
    );
  }

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 20, 4, 4),
        child: Text(
          text,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
      );

  Widget _note(String text) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
        child: Text(
          text,
          style:
              TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );

  Widget _iconButton(IconData icon, String tooltip, VoidCallback onPressed) =>
      IconButton(
        icon: Icon(icon),
        tooltip: tooltip,
        onPressed: _busy ? null : onPressed,
      );

  // ----- Party -----

  Widget _partyTab() {
    final party = _data!['party'] as Map<String, dynamic>?;
    final maxSize = _data!['max_party_size'] as int;
    final perMate = _data!['percent_per_mate'] as int;
    final members = (party?['members'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();
    final invited = (party?['invited'] as List<dynamic>? ?? const [])
        .cast<Map<String, dynamic>>();
    final busyIds = {
      for (final p in [...members, ...invited]) p['user_id'],
    };
    final friends = _list('friends');
    final canInvite =
        friends.where((f) => !busyIds.contains(f['user_id'])).toList();

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          for (final invite in _list('invites')) _inviteCard(invite),
          _bonusCard(perMate, maxSize),
          if (party != null) ...[
            _heading('Your party (${members.length}/$maxSize)'),
            for (final m in members)
              _memberTile(m, party['you_are_leader'] == true),
            for (final i in invited)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: const CircleAvatar(child: Icon(Icons.hourglass_empty)),
                title: Text(i['username'] as String),
                subtitle: const Text('Invited'),
                trailing: _iconButton(Icons.close, 'Cancel invite',
                    () => _act('party/invites/${i['id']}/decline/')),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy
                    ? null
                    : () => _confirm(
                        'Leave the party?', 'Leave', 'party/leave/'),
                icon: const Icon(Icons.logout),
                label: const Text('Leave party'),
              ),
            ),
          ],
          if (members.length < maxSize) ...[
            _heading(party == null ? 'Start a party' : 'Invite friends'),
            if (friends.isEmpty) ...[
              _note('Add friends first, then invite them to your party.'),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.icon(
                  onPressed: () => _tabs.animateTo(1),
                  icon: const Icon(Icons.person_add),
                  label: const Text('Add friends'),
                ),
              ),
            ] else if (canInvite.isEmpty)
              _note('All your friends are here or already invited.'),
            for (final f in canInvite)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: PlayerAvatar(f['username'] as String),
                title: Text(f['username'] as String),
                subtitle: Text('Level ${f['level']}'),
                trailing: OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _act('party/invite/${f['user_id']}/'),
                  child: const Text('Invite'),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _bonusCard(int perMate, int maxSize) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      color: colors.primaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            const Icon(Icons.groups, size: 36, color: Colors.amber),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '+$perMate% points per party mate',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: colors.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Up to +${perMate * (maxSize - 1)}% with a full party. A '
                    'mate counts when they are out for at least half of your '
                    'run. Join the party before you start tracking.',
                    style: TextStyle(
                        fontSize: 13, color: colors.onPrimaryContainer),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _inviteCard(Map<String, dynamic> invite) {
    final colors = Theme.of(context).colorScheme;
    final others = (invite['members'] as List<dynamic>)
        .where((name) => name != invite['from'])
        .join(', ');
    return Card(
      color: colors.secondaryContainer,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${invite['from']} invited you to a party',
                style: const TextStyle(fontWeight: FontWeight.bold)),
            if (others.isNotEmpty) Text('Also in the party: $others'),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _act('party/invites/${invite['id']}/decline/'),
                  child: const Text('Decline'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _act('party/invites/${invite['id']}/accept/'),
                  child: const Text('Join'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _memberTile(Map<String, dynamic> member, bool youAreLeader) {
    final name = member['username'] as String;
    final isYou = member['is_you'] == true;
    final running = member['running'] == true;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      leading: PlayerAvatar(name),
      title: Text(isYou ? '$name (you)' : name),
      subtitle: Text([
        'Level ${member['level']}',
        if (member['is_leader'] == true) 'Leader',
        if (running) 'Out now',
      ].join(' · ')),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (running) const Icon(Icons.directions_run, color: Colors.green),
          if (youAreLeader && !isYou)
            _iconButton(
              Icons.person_remove_outlined,
              'Remove from party',
              () => _confirm('Remove $name from the party?', 'Remove',
                  'party/kick/${member['user_id']}/'),
            ),
        ],
      ),
    );
  }

  // ----- Friends -----

  Widget _friendsTab() {
    final incoming = _list('incoming');
    final outgoing = _list('outgoing');
    final friends = _list('friends');

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _username,
                  autocorrect: false,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _addFriend(),
                  decoration: const InputDecoration(
                    labelText: 'Add a friend by username',
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _busy ? null : _addFriend,
                icon: const Icon(Icons.person_add),
                tooltip: 'Send friend request',
              ),
            ],
          ),
          if (incoming.isNotEmpty) _heading('Friend requests'),
          for (final r in incoming)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: PlayerAvatar(r['username'] as String),
              title: Text(r['username'] as String),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _iconButton(Icons.close, 'Decline',
                      () => _act('friends/requests/${r['id']}/decline/')),
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : () => _act('friends/requests/${r['id']}/accept/'),
                    child: const Text('Accept'),
                  ),
                ],
              ),
            ),
          _heading('Friends (${friends.length})'),
          if (friends.isEmpty)
            _note('No friends yet. Ask a classmate for their username!'),
          for (final f in friends)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: PlayerAvatar(f['username'] as String),
              title: Text(f['username'] as String),
              subtitle: Text('Level ${f['level']}'),
              trailing: _iconButton(
                Icons.person_remove_outlined,
                'Remove friend',
                () => _confirm('Remove ${f['username']} as a friend?',
                    'Remove', 'friends/${f['user_id']}/remove/'),
              ),
            ),
          if (outgoing.isNotEmpty) _heading('Sent requests'),
          for (final r in outgoing)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: const CircleAvatar(child: Icon(Icons.hourglass_empty)),
              title: Text(r['username'] as String),
              subtitle: const Text('Waiting for an answer'),
              trailing: _iconButton(Icons.close, 'Cancel request',
                  () => _act('friends/requests/${r['id']}/decline/')),
            ),
        ],
      ),
    );
  }
}

/// A circle with the first letter of a player's name.
class PlayerAvatar extends StatelessWidget {
  final String username;

  const PlayerAvatar(this.username, {super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return CircleAvatar(
      backgroundColor: colors.primaryContainer,
      child: Text(
        username.isEmpty ? '?' : username[0].toUpperCase(),
        style: TextStyle(color: colors.onPrimaryContainer),
      ),
    );
  }
}
