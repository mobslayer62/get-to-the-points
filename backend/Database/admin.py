from django.contrib import admin

from .models import (
    Card, EquippedCard, Friendship, GachaPull, GiftClaim, Party, PartyInvite,
    PartyMember, QuestClaim, SessionStart, StoryProgress,
    UserActivity, UserCard, WalkingSession,
)


@admin.register(SessionStart)
class SessionStartAdmin(admin.ModelAdmin):
    list_display = ["user", "session_id", "started_at"]
    list_filter = ["user"]
    readonly_fields = ["session_id", "started_at"]


@admin.register(EquippedCard)
class EquippedCardAdmin(admin.ModelAdmin):
    list_display = ["user", "slot", "card"]
    list_filter = ["user"]
    search_fields = ["user__username", "card__name"]


@admin.register(UserActivity)
class UserActivityAdmin(admin.ModelAdmin):
    list_display = (
        "user", "level", "total_points", "total_distance", "total_steps",
        "pulls_since_s", "total_pulls",
    )
    search_fields = ("user__username",)


@admin.register(WalkingSession)
class WalkingSessionAdmin(admin.ModelAdmin):
    list_display = (
        "user", "distance", "steps", "duration_seconds",
        "points_earned", "bonus_points", "party_bonus_points", "created_at",
    )
    list_filter = ("user",)
    readonly_fields = ("session_id", "created_at")


@admin.register(Card)
class CardAdmin(admin.ModelAdmin):
    list_display = [
        "name", "rarity", "effect_type", "effect_value",
        "special_type", "special_value", "special_threshold",
    ]
    list_filter = ["rarity", "effect_type", "special_type"]
    search_fields = ["name"]
    fieldsets = [
        (None, {"fields": ["name", "description", "rarity", "image_url"]}),
        ("Passive", {"fields": ["effect_type", "effect_value"]}),
        ("Special", {"fields": ["special_type", "special_value", "special_threshold"]}),
    ]


@admin.register(UserCard)
class UserCardAdmin(admin.ModelAdmin):
    list_display = ["user", "card", "quantity", "first_obtained_at"]
    list_filter = ["card__rarity"]
    search_fields = ["user__username", "card__name"]


@admin.register(StoryProgress)
class StoryProgressAdmin(admin.ModelAdmin):
    list_display = ["user", "chapter_id", "completed_at"]
    list_filter = ["chapter_id"]
    search_fields = ["user__username"]


@admin.register(GachaPull)
class GachaPullAdmin(admin.ModelAdmin):
    list_display = ["user", "card", "rarity", "was_pity", "pulled_at"]
    list_filter = ["rarity", "was_pity"]
    search_fields = ["user__username", "card__name"]


@admin.register(GiftClaim)
class GiftClaimAdmin(admin.ModelAdmin):
    """Delete a row here to let that player claim the gift again."""
    list_display = ["user", "gift", "points", "claimed_at"]
    list_filter = ["gift"]
    search_fields = ["user__username"]
    readonly_fields = ["claimed_at"]


@admin.register(QuestClaim)
class QuestClaimAdmin(admin.ModelAdmin):
    list_display = ("user", "quest_id", "period_key", "points", "claimed_at")
    list_filter = ("period_key", "user")
    search_fields = ("user__username", "quest_id")


@admin.register(Friendship)
class FriendshipAdmin(admin.ModelAdmin):
    list_display = ("from_user", "to_user", "accepted", "created_at")
    list_filter = ("accepted",)
    search_fields = ("from_user__username", "to_user__username")


class PartyMemberInline(admin.TabularInline):
    model = PartyMember
    extra = 0
    max_num = Party.MAX_SIZE


@admin.register(Party)
class PartyAdmin(admin.ModelAdmin):
    list_display = ("id", "created_at")
    inlines = [PartyMemberInline]


@admin.register(PartyInvite)
class PartyInviteAdmin(admin.ModelAdmin):
    list_display = ("party", "from_user", "to_user", "created_at")
    search_fields = ("from_user__username", "to_user__username")
