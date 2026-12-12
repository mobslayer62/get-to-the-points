"""
Daily and weekly quests.

Every player gets a set of quests each day and each week, picked from the
pools below. Each set always has the same mix: some walking quests, some
running quests and one Capture (gacha) quest. Every quest pays points, and
finishing a whole set unlocks a bonus on top.

How it works
- Progress is never stored: it is worked out from the player's saved runs
  (WalkingSession) and captures (GachaPull) inside the current day / week.
  Runs shorter than MIN_SESSION_DISTANCE_M are ignored.
  A run counts as a walk or a run with utils.is_walk (average speed).
- The day's / week's quests are picked at random, but the pick is seeded
  with the player and the period, so they stay the same all day (or week)
  and differ between players.
- Claiming stores a QuestClaim; the database refuses a second claim of the
  same quest in the same period.
- Days start at midnight and weeks on Monday, in settings.TIME_ZONE.

Every number the team may want to tune is in this file.
"""
import random
from datetime import datetime, time, timedelta
from decimal import Decimal

from django.db import IntegrityError, transaction
from django.utils import timezone

from .models import GachaPull, QuestClaim, UserActivity, WalkingSession
from .utils import is_walk

DAILY = "daily"
WEEKLY = "weekly"

WALK = "walk"
RUN = "run"
CAPTURE = "capture"

# How many quests of each kind a player gets per period.
QUESTS_PER_PERIOD = {
    DAILY: {WALK: 2, RUN: 2, CAPTURE: 1},
    WEEKLY: {WALK: 2, RUN: 2, CAPTURE: 1},
}

# A walk or run shorter than this doesn't count toward any quest, so
# starting and stopping on the spot can't finish "Finish 2 walks" quests.
# (Sessions this long must also have a believable speed, see utils.py.)
MIN_SESSION_DISTANCE_M = Decimal("200")

# Points for finishing every quest of the period (claimed separately).
COMPLETION_BONUS = {
    DAILY: 25,
    WEEKLY: 150,
}

# What a quest can measure. Distances are metres, durations seconds.
METRIC_WALK_DISTANCE = "walk_distance"
METRIC_RUN_DISTANCE = "run_distance"
METRIC_WALK_SESSIONS = "walk_sessions"
METRIC_RUN_SESSIONS = "run_sessions"
METRIC_WALK_DURATION = "walk_duration"
METRIC_RUN_DURATION = "run_duration"
METRIC_LONGEST_WALK = "longest_walk"
METRIC_LONGEST_RUN = "longest_run"
METRIC_CAPTURES = "captures"


def _q(qid, kind, metric, target, reward, title, description):
    return {
        "id": qid,
        "kind": kind,
        "metric": metric,
        "target": target,
        "reward": reward,
        "title": title,
        "description": description,
    }


# Quest ids must be unique across both pools and never reused for a
# different quest (claims are stored by id). Max 40 characters.
POOLS = {
    DAILY: {
        WALK: [
            _q("d_walk_1km", WALK, METRIC_WALK_DISTANCE, 1000, 15,
               "Stroll", "Walk 1 km today."),
            _q("d_walk_2km", WALK, METRIC_WALK_DISTANCE, 2000, 25,
               "Long stroll", "Walk 2 km today."),
            _q("d_walk_once", WALK, METRIC_WALK_SESSIONS, 1, 10,
               "Step outside", "Finish 1 walk today."),
            _q("d_walk_20min", WALK, METRIC_WALK_DURATION, 20 * 60, 20,
               "Take your time", "Walk for 20 minutes in total today."),
            _q("d_walk_twice", WALK, METRIC_WALK_SESSIONS, 2, 20,
               "Two walks", "Finish 2 walks today."),
        ],
        RUN: [
            _q("d_run_1km", RUN, METRIC_RUN_DISTANCE, 1000, 20,
               "Quick jog", "Run 1 km today."),
            _q("d_run_3km", RUN, METRIC_RUN_DISTANCE, 3000, 40,
               "Daily 3K", "Run 3 km today."),
            _q("d_run_once", RUN, METRIC_RUN_SESSIONS, 1, 15,
               "Lace up", "Finish 1 run today."),
            _q("d_run_15min", RUN, METRIC_RUN_DURATION, 15 * 60, 25,
               "Keep moving", "Run for 15 minutes in total today."),
            _q("d_run_single_2km", RUN, METRIC_LONGEST_RUN, 2000, 30,
               "No stopping", "Run 2 km in a single run today."),
        ],
        CAPTURE: [
            _q("d_capture_1", CAPTURE, METRIC_CAPTURES, 1, 5,
               "Try your luck", "Capture 1 card today."),
            _q("d_capture_3", CAPTURE, METRIC_CAPTURES, 3, 10,
               "Card hunter", "Capture 3 cards today."),
        ],
    },
    WEEKLY: {
        WALK: [
            _q("w_walk_10km", WALK, METRIC_WALK_DISTANCE, 10000, 100,
               "Walker", "Walk 10 km this week."),
            _q("w_walk_20km", WALK, METRIC_WALK_DISTANCE, 20000, 175,
               "Trailblazer", "Walk 20 km this week."),
            _q("w_walk_5x", WALK, METRIC_WALK_SESSIONS, 5, 75,
               "Daily walker", "Finish 5 walks this week."),
            _q("w_walk_2h", WALK, METRIC_WALK_DURATION, 2 * 60 * 60, 125,
               "Out and about", "Walk for 2 hours in total this week."),
            _q("w_walk_single_5km", WALK, METRIC_LONGEST_WALK, 5000, 100,
               "Hike", "Walk 5 km in a single walk this week."),
        ],
        RUN: [
            _q("w_run_10km", RUN, METRIC_RUN_DISTANCE, 10000, 125,
               "Runner", "Run 10 km this week."),
            _q("w_run_25km", RUN, METRIC_RUN_DISTANCE, 25000, 250,
               "Distance runner", "Run 25 km this week."),
            _q("w_run_3x", RUN, METRIC_RUN_SESSIONS, 3, 75,
               "Routine", "Finish 3 runs this week."),
            _q("w_run_1h", RUN, METRIC_RUN_DURATION, 60 * 60, 125,
               "Endurance", "Run for 1 hour in total this week."),
            _q("w_run_single_5km", RUN, METRIC_LONGEST_RUN, 5000, 125,
               "5K", "Run 5 km in a single run this week."),
        ],
        CAPTURE: [
            _q("w_capture_10", CAPTURE, METRIC_CAPTURES, 10, 45,
               "Collector", "Capture 10 cards this week."),
            _q("w_capture_20", CAPTURE, METRIC_CAPTURES, 20, 90,
               "Big collector", "Capture 20 cards this week."),
        ],
    },
}

BONUS_IDS = {DAILY: "daily_all", WEEKLY: "weekly_all"}

QUESTS_BY_ID = {
    quest["id"]: (period, quest)
    for period, kinds in POOLS.items()
    for quests in kinds.values()
    for quest in quests
}


def _check_pools():
    ids = [q["id"] for kinds in POOLS.values() for qs in kinds.values() for q in qs]
    ids += list(BONUS_IDS.values())
    if len(ids) != len(set(ids)):
        raise ValueError("Quest ids must be unique.")
    for period, counts in QUESTS_PER_PERIOD.items():
        for kind, count in counts.items():
            if len(POOLS[period][kind]) < count:
                raise ValueError(f"Not enough {period} {kind} quests in the pool.")


_check_pools()


class QuestError(Exception):
    """A rule was broken; the message is safe to show to the player."""


# ----- Periods -----

def period_bounds(period, now=None):
    """(period_key, start, end) of the day or week containing `now`."""
    now = timezone.localtime(now or timezone.now())
    today = now.date()
    if period == DAILY:
        first_day, days = today, 1
        key = today.isoformat()
    else:
        first_day, days = today - timedelta(days=today.weekday()), 7
        year, week, _ = today.isocalendar()
        key = f"{year}-W{week:02d}"
    tz = timezone.get_current_timezone()
    start = timezone.make_aware(datetime.combine(first_day, time.min), tz)
    end = timezone.make_aware(
        datetime.combine(first_day + timedelta(days=days), time.min), tz
    )
    return key, start, end


def quests_for(user, period, period_key):
    """The player's quests for that period, in a fixed order."""
    rng = random.Random(f"{user.id}:{period}:{period_key}")
    picked = []
    for kind, count in QUESTS_PER_PERIOD[period].items():
        picked += rng.sample(POOLS[period][kind], count)
    return picked


# ----- Progress -----

def _progress_values(user, start, end):
    """Every metric's value for runs and captures in [start, end)."""
    values = {
        METRIC_WALK_DISTANCE: Decimal("0"),
        METRIC_RUN_DISTANCE: Decimal("0"),
        METRIC_WALK_SESSIONS: 0,
        METRIC_RUN_SESSIONS: 0,
        METRIC_WALK_DURATION: 0,
        METRIC_RUN_DURATION: 0,
        METRIC_LONGEST_WALK: Decimal("0"),
        METRIC_LONGEST_RUN: Decimal("0"),
    }
    sessions = WalkingSession.objects.filter(
        user=user,
        created_at__gte=start,
        created_at__lt=end,
        distance__gte=MIN_SESSION_DISTANCE_M,
    ).values_list("distance", "duration_seconds")
    for distance, duration in sessions:
        kind = "walk" if is_walk(distance, duration) else "run"
        values[f"{kind}_distance"] += distance
        values[f"{kind}_sessions"] += 1
        values[f"{kind}_duration"] += duration
        longest = f"longest_{kind}"
        values[longest] = max(values[longest], distance)

    values[METRIC_CAPTURES] = GachaPull.objects.filter(
        user=user, pulled_at__gte=start, pulled_at__lt=end
    ).count()
    return values


def _format(metric, value):
    if metric.endswith("distance") or metric.startswith("longest"):
        return f"{Decimal(value) / 1000:.2f} km"
    if metric.endswith("duration"):
        return f"{int(value) // 60} min"
    return str(int(value))


def _quest_state(quest, values, claimed_ids):
    metric = quest["metric"]
    target = quest["target"]
    progress = min(values[metric], target)
    completed = values[metric] >= target
    return {
        "id": quest["id"],
        "kind": quest["kind"],
        "title": quest["title"],
        "description": quest["description"],
        "reward": quest["reward"],
        "metric": metric,
        "target": target,
        "progress": float(progress),
        "fraction": float(progress) / target if target else 1.0,
        "progress_label": f"{_format(metric, progress)} / {_format(metric, target)}",
        "completed": completed,
        "claimed": quest["id"] in claimed_ids,
    }


def period_overview(user, period, now=None):
    """Everything the quests screen shows for one period."""
    key, start, end = period_bounds(period, now)
    values = _progress_values(user, start, end)
    claimed_ids = set(
        QuestClaim.objects.filter(user=user, period_key=key)
        .values_list("quest_id", flat=True)
    )
    quests = [_quest_state(q, values, claimed_ids) for q in quests_for(user, period, key)]

    done = sum(q["completed"] for q in quests)
    bonus_id = BONUS_IDS[period]
    bonus = {
        "id": bonus_id,
        "title": "Complete every " + ("daily" if period == DAILY else "weekly") + " quest",
        "reward": COMPLETION_BONUS[period],
        "progress": done,
        "target": len(quests),
        "fraction": done / len(quests),
        "progress_label": f"{done} / {len(quests)}",
        "completed": done == len(quests),
        "claimed": bonus_id in claimed_ids,
    }
    return {
        "period": key,
        "resets_at": end.isoformat(),
        "quests": quests,
        "bonus": bonus,
    }


def claimable_count(overviews):
    return sum(
        1
        for o in overviews
        for q in o["quests"] + [o["bonus"]]
        if q["completed"] and not q["claimed"]
    )


def quests_overview(user, now=None):
    daily = period_overview(user, DAILY, now)
    weekly = period_overview(user, WEEKLY, now)
    return {
        "daily": daily,
        "weekly": weekly,
        "claimable": claimable_count([daily, weekly]),
    }


# ----- Claiming -----

def claim_quest(user, quest_id, now=None):
    """
    Pay out a finished quest (or a period's completion bonus) once.
    Returns (points_awarded, activity). Raises QuestError otherwise.
    """
    if quest_id in BONUS_IDS.values():
        period = DAILY if quest_id == BONUS_IDS[DAILY] else WEEKLY
    elif quest_id in QUESTS_BY_ID:
        period = QUESTS_BY_ID[quest_id][0]
    else:
        raise QuestError("There is no such quest.")

    with transaction.atomic():
        UserActivity.objects.get_or_create(user=user)
        activity = UserActivity.objects.select_for_update().get(user=user)

        overview = period_overview(user, period, now)
        if quest_id == overview["bonus"]["id"]:
            quest = overview["bonus"]
        else:
            quest = next((q for q in overview["quests"] if q["id"] == quest_id), None)
            if quest is None:
                raise QuestError("This quest isn't one of your current quests.")

        if quest["claimed"]:
            raise QuestError("You already claimed this quest.")
        if not quest["completed"]:
            raise QuestError("This quest isn't finished yet.")

        try:
            with transaction.atomic():
                QuestClaim.objects.create(
                    user=user,
                    quest_id=quest_id,
                    period_key=overview["period"],
                    points=quest["reward"],
                )
        except IntegrityError:           # claimed at the same moment elsewhere
            raise QuestError("You already claimed this quest.")

        activity.total_points += quest["reward"]
        activity.save(update_fields=["total_points"])

    return quest["reward"], activity
