"""
One-time points gifts, shown in a popup the first time a player opens a
screen. FOR TESTING: they let testers try Capture pity and every story
chapter without walking 20 km first.

Turn them all off by setting GIFTS_ENABLED = False (then redeploy).
Each player can claim each gift once; the claim is stored as a GiftClaim.
To let someone claim a gift again, delete their GiftClaim in the admin.

The app asks for a screen's gift through that screen's normal data:
  GET /api/gacha/  -> "gift": {...} or null   (the "capture" gift)
  GET /api/story/  -> "gift": {...} or null   (the "story" gift)
and claims it with POST /api/gifts/<gift>/claim/.
"""

from django.db import IntegrityError, transaction

from .gacha import PITY_PULLS, TEN_PULL_COST, TEN_PULL_SIZE
from .models import GiftClaim, UserActivity
from .progression import LEVEL_UP_COSTS, MAX_LEVEL

GIFTS_ENABLED = True   # testing only: set to False to stop giving these out

# Enough ×10 captures to reach the guaranteed S (50 captures = 5 × 10).
CAPTURE_GIFT_POINTS = (PITY_PULLS // TEN_PULL_SIZE) * TEN_PULL_COST          # 900
# Enough to level from 1 to 5, which unlocks every story chapter.
STORY_GIFT_POINTS = sum(LEVEL_UP_COSTS[level] for level in range(1, MAX_LEVEL))  # 1150

GIFTS = {
    "capture": {
        "points": CAPTURE_GIFT_POINTS,
        "title": "A gift to start capturing!",
        "message": (
            f"Here are {CAPTURE_GIFT_POINTS:,} points to get you started on "
            f"Capture. That's {PITY_PULLS // TEN_PULL_SIZE} ×{TEN_PULL_SIZE} "
            f"captures ({PITY_PULLS} cards), enough to reach the guaranteed "
            f"S card."
        ),
        "button": f"Claim {CAPTURE_GIFT_POINTS:,} points",
    },
    "story": {
        "points": STORY_GIFT_POINTS,
        "title": "A gift for your story!",
        "message": (
            f"Here are {STORY_GIFT_POINTS:,} points to get you started on "
            f"the Story. That's enough to level up to level {MAX_LEVEL} and "
            f"unlock every chapter. Use the Level up button on this page."
        ),
        "button": f"Claim {STORY_GIFT_POINTS:,} points",
    },
}


class GiftError(Exception):
    """The gift doesn't exist or gifts are switched off."""


def gift_for(user, key):
    """The gift to show this player on that screen, or None."""
    gift = GIFTS.get(key)
    if not GIFTS_ENABLED or gift is None:
        return None
    if GiftClaim.objects.filter(user=user, gift=key).exists():
        return None
    return {"id": key, **gift}


def claim_gift(user, key):
    """
    Give the gift's points once. Returns (points_awarded, activity);
    points_awarded is 0 if this player already claimed it.
    """
    gift = GIFTS.get(key)
    if not GIFTS_ENABLED or gift is None:
        raise GiftError("There is no such gift.")
    with transaction.atomic():
        UserActivity.objects.get_or_create(user=user)
        activity = UserActivity.objects.select_for_update().get(user=user)
        if GiftClaim.objects.filter(user=user, gift=key).exists():
            return 0, activity
        try:
            with transaction.atomic():
                GiftClaim.objects.create(user=user, gift=key, points=gift["points"])
        except IntegrityError:          # claimed at the same moment elsewhere
            return 0, activity
        activity.total_points += gift["points"]
        activity.save(update_fields=["total_points"])
    return gift["points"], activity
