import 'package:flutter/material.dart';

/// Parses "#RRGGBB" from the server into a Color.
Color colorFromHex(String? hex, {Color fallback = Colors.grey}) {
  if (hex == null) return fallback;
  final clean = hex.replaceFirst('#', '');
  final value = int.tryParse(clean, radix: 16);
  if (value == null || clean.length != 6) return fallback;
  return Color(0xFF000000 | value);
}

/// Width ÷ height of the character art in assets/sprites/ (884 × 1080 px).
const double spriteAspect = 884 / 1080;

/// A story character: their drawing from assets/sprites/ (named by the
/// server's "sprite" field), or a coloured placeholder figure when there is
/// no drawing. Dimmed characters are darkened, not faded, so overlapping
/// characters don't show through each other.
class CharacterSprite extends StatelessWidget {
  final Map<String, dynamic> character;
  final double height;
  final bool dimmed;

  const CharacterSprite({
    super.key,
    required this.character,
    required this.height,
    this.dimmed = false,
  });

  @override
  Widget build(BuildContext context) {
    final sprite = (character['sprite'] as String?) ?? '';
    if (sprite.isEmpty) {
      return _PlaceholderFigure(
          character: character, height: height, dimmed: dimmed);
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(end: dimmed ? 0.45 : 0.0),
      duration: const Duration(milliseconds: 200),
      builder: (context, shade, child) => ColorFiltered(
        // Paints black over the drawing only (not its transparent parts).
        colorFilter: ColorFilter.mode(
          Color.fromRGBO(0, 0, 0, shade),
          BlendMode.srcATop,
        ),
        child: child,
      ),
      child: Image.asset(
        'assets/sprites/$sprite',
        height: height,
        width: height * spriteAspect,
        fit: BoxFit.contain,
        alignment: Alignment.bottomCenter,
        filterQuality: FilterQuality.medium,
        // A missing file falls back to the placeholder instead of crashing.
        errorBuilder: (context, error, stack) => _PlaceholderFigure(
            character: character, height: height, dimmed: dimmed),
      ),
    );
  }
}

/// Coloured head-and-body silhouette with the character's initial, used
/// when a character has no drawing.
class _PlaceholderFigure extends StatelessWidget {
  final Map<String, dynamic> character;
  final double height;
  final bool dimmed;

  const _PlaceholderFigure({
    required this.character,
    required this.height,
    required this.dimmed,
  });

  @override
  Widget build(BuildContext context) {
    final color = colorFromHex(character['color'] as String?);
    final name = (character['name'] as String?) ?? '?';
    final letter = name.trim().isEmpty ? '?' : name.trim().split(' ').last[0];
    final head = height * 0.3;

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 200),
      opacity: dimmed ? 0.45 : 1,
      child: SizedBox(
        height: height,
        width: height * 0.55,
        child: Column(
          children: [
            Container(
              width: head,
              height: head,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 3),
              ),
            ),
            SizedBox(height: height * 0.02),
            Expanded(
              child: Container(
                width: height * 0.5,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color,
                  border: Border.all(color: Colors.white, width: 3),
                  borderRadius: BorderRadius.vertical(
                    top: Radius.circular(height * 0.2),
                  ),
                ),
                child: Text(
                  letter,
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: height * 0.15,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
