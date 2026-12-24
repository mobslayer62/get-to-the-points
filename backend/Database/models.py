from django.db import models
from django.contrib.auth.models import User
from django.db.models.functions import Greatest, Least
import uuid


class UserActivity(models.Model):
    user = models.OneToOneField(
        User,
        on_delete=models.CASCADE
    )

    total_distance = models.DecimalField(
        max_digits=12,
        decimal_places=2,
        default=0
    )

    total_points = models.PositiveIntegerField(default=0)
    total_steps = models.PositiveIntegerField(default=0)

    # Story level (1-5). Raised by spending points, see progression.py
    level = models.PositiveSmallIntegerField(default=1)

    # Gacha: pulls since the last S card (for pity), and lifetime pulls
    pulls_since_s = models.PositiveIntegerField(default=0)
    total_pulls = models.PositiveIntegerField(default=0)

    # The tutorial's run bonus can only be claimed once
    tutorial_bonus_claimed = models.BooleanField(default=False)

class WalkingSession(models.Model):
    session_id = models.UUIDField(
        default=uuid.uuid4,
        unique=True
    )

    user = models.ForeignKey(
        User,
        on_delete=models.CASCADE
    )

    distance = models.DecimalField(
        max_digits=12,
        decimal_places=2
    )

    steps = models.PositiveIntegerField(default=0)

    duration_seconds = models.PositiveIntegerField(default=0)

    # Total points for the run, including bonus_points from cards.
    # party_bonus_points is on top of that and also part of the total.
    points_earned = models.PositiveIntegerField(default=0)
    bonus_points = models.PositiveIntegerField(default=0)

    # Per-card bonus breakdown worked out when the run was saved. Stored
    # because some specials depend on the player's lifetime distance at
    # that moment, which can't be recomputed later.
    card_bonus_breakdown = models.JSONField(default=list, blank=True)

    # Snapshot of the player's loadout when this session was saved, so
    # card benefits can be worked out (or audited) per session later.
    equipped_cards = models.ManyToManyField(
        "Card",
        blank=True,
        related_name="sessions_equipped_in"
    )

    # The party the player was in when the run started, and the bonus for
    # party mates who were out at the same time (see parties.py). The bonus
    # can still grow after the run is saved, when those mates finish.
    party = models.ForeignKey(
        "Party",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="sessions"
    )
    party_mates = models.PositiveSmallIntegerField(default=0)
    party_bonus_points = models.PositiveIntegerField(default=0)

    # When start-session was called. Empty for runs saved before parties.
    started_at = models.DateTimeField(null=True, blank=True)

    created_at = models.DateTimeField(auto_now_add=True)

class Card(models.Model):
    """A card that exists in the game (the catalog the gachapon pulls from)."""

    RARITY_CHOICES = [
        ("A", "A"),
        ("A+", "A+"),
        ("S", "S"),
    ]

    name = models.CharField(max_length=100, unique=True)
    description = models.TextField(blank=True)
    rarity = models.CharField(
        max_length=20,
        choices=RARITY_CHOICES,
        default="A"
    )
    image_url = models.URLField(blank=True)

    # What the card does when equipped for a run. A card has up to two
    # benefits: a passive (effect_*) and a special (special_*). Both are
    # worked out in utils.calculate_card_bonuses; add new types there too.
    EFFECT_NONE = "none"

    # ----- Passive -----
    EFFECT_POINTS_PERCENT = "points_percent"
    EFFECT_WALK_POINTS_PERCENT = "walk_points_percent"
    EFFECT_RUN_POINTS_PERCENT = "run_points_percent"
    EFFECT_FLAT_POINTS = "flat_points"
    EFFECT_CHOICES = [
        (EFFECT_NONE, "No effect"),
        (EFFECT_POINTS_PERCENT, "+% of the run's base points"),
        (EFFECT_WALK_POINTS_PERCENT, "+% of the run's base points (walks only)"),
        (EFFECT_RUN_POINTS_PERCENT, "+% of the run's base points (runs only)"),
        (EFFECT_FLAT_POINTS, "+flat points per run"),
    ]

    effect_type = models.CharField(
        max_length=30,
        choices=EFFECT_CHOICES,
        default=EFFECT_NONE
    )
    effect_value = models.PositiveIntegerField(
        default=0,
        help_text=(
            "For the '+%' types: the percent, e.g. 25 = +25% of the run's base "
            "points. For '+flat points': points added per run. "
            "Ignored for 'No effect'."
        ),
    )

    # ----- Special -----
    SPECIAL_DISTANCE_MILESTONE = "distance_milestone"
    SPECIAL_WALK_DISTANCE = "walk_distance"
    SPECIAL_RUN_DISTANCE = "run_distance"
    SPECIAL_MIN_DURATION = "min_duration"
    SPECIAL_CHOICES = [
        (EFFECT_NONE, "No special"),
        (SPECIAL_DISTANCE_MILESTONE,
         "+points every time total (lifetime) distance passes another X m"),
        (SPECIAL_WALK_DISTANCE, "+points per X m walked in the run (walks only)"),
        (SPECIAL_RUN_DISTANCE, "+points per X m run in the session (runs only)"),
        (SPECIAL_MIN_DURATION, "+points if the run lasts at least X minutes"),
    ]

    special_type = models.CharField(
        max_length=30,
        choices=SPECIAL_CHOICES,
        default=EFFECT_NONE
    )
    special_value = models.PositiveIntegerField(
        default=0,
        help_text="Points the special grants each time it triggers.",
    )
    special_threshold = models.PositiveIntegerField(
        default=0,
        help_text=(
            "The X in the special: metres for the distance specials "
            "(5000 = every 5 km), minutes for 'lasts at least'."
        ),
    )

    def __str__(self):
        return f"{self.name} ({self.rarity})"


class UserCard(models.Model):
    """One row per (user, card) pair; duplicates bump `quantity`."""

    user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="card_storage"
    )

    card = models.ForeignKey(
        Card,
        on_delete=models.CASCADE
    )

    quantity = models.PositiveIntegerField(default=1)

    first_obtained_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["user", "card"],
                name="unique_card_per_user"
            )
        ]

    def __str__(self):
        return f"{self.user.username}: {self.card.name} x{self.quantity}"


class EquippedCard(models.Model):
    """
    One of the (up to) MAX_SLOTS cards a player brings into a session.

    The database itself refuses two cards in the same slot and the same
    card in two slots, so duplicates are impossible even if the API is
    bypassed.
    """

    MAX_SLOTS = 4

    user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="equipped_cards"
    )

    card = models.ForeignKey(
        Card,
        on_delete=models.CASCADE
    )

    slot = models.PositiveSmallIntegerField()  # 1..MAX_SLOTS

    class Meta:
        ordering = ["slot"]
        constraints = [
            models.UniqueConstraint(
                fields=["user", "slot"],
                name="one_card_per_slot"
            ),
            models.UniqueConstraint(
                fields=["user", "card"],
                name="no_duplicate_equipped_card"
            ),
            models.CheckConstraint(
                condition=models.Q(slot__gte=1) & models.Q(slot__lte=4),
                name="equipped_slot_in_range"
            ),
        ]

    def __str__(self):
        return f"{self.user.username} slot {self.slot}: {self.card.name}"


class SessionStart(models.Model):
    """
    A run the player has started but not finished yet.

    The loadout is locked in here the moment the run starts, so changing
    equipped cards mid-run has no effect on that run. finish-session only
    accepts session ids that have a SessionStart, then copies the locked
    cards onto the WalkingSession and deletes this row.
    """

    session_id = models.UUIDField(unique=True)

    user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="session_starts"
    )

    equipped_cards = models.ManyToManyField(
        Card,
        blank=True,
        related_name="session_starts"
    )

    # Locked in at the start, like the cards
    party = models.ForeignKey(
        "Party",
        null=True,
        blank=True,
        on_delete=models.SET_NULL,
        related_name="session_starts"
    )

    started_at = models.DateTimeField(auto_now_add=True)

    def __str__(self):
        return f"{self.user.username} started {self.started_at:%Y-%m-%d %H:%M}"


class GiftClaim(models.Model):
    """
    A one-time points gift a player has claimed (see gifts.py), e.g. the
    testing gift shown the first time they open Capture. One row per player
    per gift, so a gift can never be claimed twice. Delete the row in the
    admin to let a player claim it again.
    """

    user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="gift_claims"
    )
    gift = models.CharField(max_length=30)
    points = models.PositiveIntegerField()
    claimed_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(fields=["user", "gift"], name="one_claim_per_gift"),
        ]

    def __str__(self):
        return f"{self.user.username}: {self.gift} (+{self.points})"


class QuestClaim(models.Model):
    """
    A daily or weekly quest (or a period's completion bonus) a player has
    claimed, see quests.py. One row per player, quest and period, so a
    quest's points can only be collected once per day / week.
    """

    user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="quest_claims"
    )
    quest_id = models.CharField(max_length=40)
    # "2026-12-12" for daily quests, "2026-W50" for weekly ones
    period_key = models.CharField(max_length=10)
    points = models.PositiveIntegerField()
    claimed_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["user", "quest_id", "period_key"],
                name="one_claim_per_quest_period",
            ),
        ]

    def __str__(self):
        return f"{self.user.username}: {self.quest_id} {self.period_key} (+{self.points})"


# ----- Keep loadouts valid -----

from django.db.models.signals import post_delete, pre_delete  # noqa: E402
from django.dispatch import receiver  # noqa: E402


@receiver(post_delete, sender=UserCard)
def unequip_lost_card(sender, instance, **kwargs):
    """
    When a player loses a card (deleted in the admin, or by any future
    code), unequip it right away and close the gap in their slots.
    Deleting the Card itself already unequips it via on_delete=CASCADE.
    """
    from .utils import compact_equipped_slots

    removed, _ = EquippedCard.objects.filter(
        user_id=instance.user_id, card_id=instance.card_id
    ).delete()
    if removed:
        compact_equipped_slots(instance.user_id)


@receiver(pre_delete, sender=Card)
def remember_players_with_card_equipped(sender, instance, **kwargs):
    """Note who has this card equipped before the cascade removes it."""
    instance._equipped_user_ids = list(
        EquippedCard.objects
        .filter(card=instance)
        .values_list("user_id", flat=True)
        .distinct()
    )


@receiver(post_delete, sender=Card)
def close_gaps_after_card_removed(sender, instance, **kwargs):
    """A card was removed from the game: close the gap in those loadouts."""
    from .utils import compact_equipped_slots

    for user_id in getattr(instance, "_equipped_user_ids", []):
        compact_equipped_slots(user_id)


class StoryProgress(models.Model):
    """One row per chapter a player has finished reading."""

    user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="story_progress"
    )

    # Matches an "id" in story_data.CHAPTERS
    chapter_id = models.CharField(max_length=50)

    completed_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["user", "chapter_id"],
                name="unique_chapter_per_user"
            )
        ]


class GachaPull(models.Model):
    """One row per card pulled from the gacha (history / auditing)."""

    user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="gacha_pulls"
    )

    card = models.ForeignKey(
        Card,
        on_delete=models.CASCADE
    )

    # Rarity at the time of the pull, in case the card is changed later
    rarity = models.CharField(max_length=20)

    # True if this S came from the pity guarantee
    was_pity = models.BooleanField(default=False)

    pulled_at = models.DateTimeField(auto_now_add=True)


# ----- Friends and parties -----

class Friendship(models.Model):
    """
    A friend request, and the friendship once `accepted` is True.

    There is one row per pair of players, whoever asked first: the database
    refuses a second row for the same two players in either direction.
    """

    from_user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="friendships_sent"
    )
    to_user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="friendships_received"
    )
    accepted = models.BooleanField(default=False)
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                Least("from_user", "to_user"),
                Greatest("from_user", "to_user"),
                name="one_friendship_per_pair",
            ),
            models.CheckConstraint(
                condition=~models.Q(from_user=models.F("to_user")),
                name="no_self_friendship",
            ),
        ]

    def __str__(self):
        state = "friends" if self.accepted else "requested"
        return f"{self.from_user.username} -> {self.to_user.username} ({state})"


class Party(models.Model):
    """
    Up to MAX_SIZE players who earn a small bonus for running together.
    The leader is whoever has been in the party longest, so it never needs
    updating when someone leaves.
    """

    MAX_SIZE = 4

    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        verbose_name_plural = "parties"

    def __str__(self):
        return f"Party {self.pk}"


class PartyMember(models.Model):
    """
    A player's place in a party.

    The one-to-one user means a player is in at most one party. Like card
    slots, every member takes a slot 1..4 that nobody else in the party can
    have, so the database itself refuses a fifth member.
    """

    party = models.ForeignKey(
        Party,
        on_delete=models.CASCADE,
        related_name="members"
    )
    user = models.OneToOneField(
        User,
        on_delete=models.CASCADE,
        related_name="party_membership"
    )
    slot = models.PositiveSmallIntegerField()  # 1..Party.MAX_SIZE
    joined_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        ordering = ["id"]  # longest-standing member (the leader) first
        constraints = [
            models.UniqueConstraint(
                fields=["party", "slot"],
                name="one_member_per_party_slot",
            ),
            models.CheckConstraint(
                condition=models.Q(slot__gte=1) & models.Q(slot__lte=4),
                name="party_slot_in_range",
            ),
        ]

    def __str__(self):
        return f"{self.user.username} in party {self.party_id}"


class PartyInvite(models.Model):
    """An invitation that hasn't been answered. Accepting or declining deletes it."""

    party = models.ForeignKey(
        Party,
        on_delete=models.CASCADE,
        related_name="invites"
    )
    from_user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="party_invites_sent"
    )
    to_user = models.ForeignKey(
        User,
        on_delete=models.CASCADE,
        related_name="party_invites"
    )
    created_at = models.DateTimeField(auto_now_add=True)

    class Meta:
        constraints = [
            models.UniqueConstraint(
                fields=["party", "to_user"],
                name="one_invite_per_party_and_player",
            ),
        ]

    def __str__(self):
        return f"{self.from_user.username} invited {self.to_user.username}"
