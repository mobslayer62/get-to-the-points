import 'package:flutter/material.dart';

import 'api_service.dart';
import 'tutorial.dart';

/// Shows a one-time points gift (the server decides which, see
/// backend/Database/gifts.py) and claims it when the player taps the button.
///
/// [gift] is the "gift" object from the screen's data, or null when there is
/// nothing to give. Not shown during the tutorial; the gift waits for the
/// next visit instead. Returns true if points were added.
Future<bool> showGiftIfAny(BuildContext context, dynamic gift) async {
  if (gift is! Map<String, dynamic>) return false;
  if (TutorialController.instance.active) return false;

  final claimed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _GiftDialog(gift: gift),
  );
  if (claimed == true && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('+${gift['points']} points added!')),
    );
  }
  return claimed == true;
}

class _GiftDialog extends StatefulWidget {
  final Map<String, dynamic> gift;

  const _GiftDialog({required this.gift});

  @override
  State<_GiftDialog> createState() => _GiftDialogState();
}

class _GiftDialogState extends State<_GiftDialog> {
  bool _claiming = false;
  String? _error;

  Future<void> _claim() async {
    setState(() {
      _claiming = true;
      _error = null;
    });
    try {
      await ApiService.claimGift(widget.gift['id'] as String);
      if (mounted) Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _claiming = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final gift = widget.gift;
    return AlertDialog(
      icon: const Icon(Icons.card_giftcard, size: 40, color: Colors.amber),
      title: Text(gift['title'] as String? ?? 'A gift for you!',
          textAlign: TextAlign.center),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.stars, color: Colors.amber),
              const SizedBox(width: 6),
              Text(
                '+${gift['points']} points',
                style:
                    const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(gift['message'] as String? ?? '', textAlign: TextAlign.center),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
        ],
      ),
      actionsAlignment: MainAxisAlignment.center,
      actions: [
        FilledButton.icon(
          onPressed: _claiming ? null : _claim,
          icon: _claiming
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.redeem),
          label: Text(gift['button'] as String? ?? 'Claim'),
        ),
      ],
    );
  }
}
