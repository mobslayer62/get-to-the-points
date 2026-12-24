"""
Parties of up to 4 friends, and the bonus for running together.

The party bonus
- Each party mate who was out at the same time adds BONUS_PERCENT_PER_MATE
  percent of the run's base points: +5% / +10% / +15% for 1 / 2 / 3 mates.
- It is added next to the card bonuses. Like them it is based on the base
  points only, so party and card bonuses never multiply each other.
- A mate counts when their own saved run overlaps at least MIN_OVERLAP of
  this run's time and is at least MIN_MATE_DISTANCE_M long. Being in a party,
  or pressing Start and sitting down, gives nobody a bonus.
- Party mates never all stop at the same second. Whoever finishes first gets
  their bonus later: when a run is saved, the bonuses of the party runs it
  overlaps with are worked out again and the extra points are paid out.
- The party is locked in when a run starts, like the equipped cards.
- Where players are is not checked or stored, only when they were running.

Every number the team may want to tune is at the top of this file.
"""
from collections import defaultdict
from datetime import timedelta
from decimal import Decimal

from django.db import IntegrityError, transaction
from django.db.models import F, Q
from django.utils import timezone

from .friends import SocialError, are_friends, friends_of
from .models import (
    Friendship, Party, PartyInvite, PartyMember, SessionStart, UserActivity,
    WalkingSession,
)
from .utils import MAX_SESSION_DURATION_S

# ----- Tuning -----
BONUS_PERCENT_PER_MATE = 5
MIN_OVERLAP = 0.5                      # share of the run a mate must be out for
MIN_MATE_DISTANCE_M = Decimal("200")   # same minimum as quests


# ----- Joining and leaving -----

def party_id_of(user):
    """The id of the player's current party, or None."""
    return (
        PartyMember.objects.filter(user=user)
        .values_list("party_id", flat=True)
        .first()
    )


def _join(party, user):
    """Give the player the first free slot. Raises SocialError when full."""
    taken = set(party.members.values_list("slot", flat=True))
    free = [s for s in range(1, Party.MAX_SIZE + 1) if s not in taken]
    if not free:
        raise SocialError(f"That party is full ({Party.MAX_SIZE} players).")
    try:
        with transaction.atomic():
            PartyMember.objects.create(party=party, user=user, slot=free[0])
    except IntegrityError:          # someone else took the slot just now
        raise SocialError("Something changed, please try again.")


def _remove_member(member):
    """Take a player out of their party; the last one out closes it."""
    party = member.party
    party.invites.filter(from_user_id=member.user_id).delete()
    member.delete()
    if not party.members.exists():
        party.delete()


def invite_friend(user, friend_id):
    """Invite a friend. Starts a party if the player isn't in one yet."""
    if not are_friends(user.id, friend_id):
        raise SocialError("You can only invite friends to your party.")

    with transaction.atomic():
        party = Party.objects.select_for_update().filter(members__user=user).first()
        if party is None:
            party = Party.objects.create()
            _join(party, user)

        if party.members.filter(user_id=friend_id).exists():
            raise SocialError("That player is already in your party.")
        if party.members.count() >= Party.MAX_SIZE:
            raise SocialError(f"Your party is full ({Party.MAX_SIZE} players).")
        invite, created = PartyInvite.objects.get_or_create(
            party=party, to_user_id=friend_id, defaults={"from_user": user}
        )
        if not created:
            raise SocialError("That player is already invited.")
    return f"Invited {invite.to_user.username} to your party."


def accept_invite(user, invite_id):
    with transaction.atomic():
        invite = (
            PartyInvite.objects
            .select_related("party")
            .filter(id=invite_id, to_user=user)
            .first()
        )
        if invite is None:
            raise SocialError("That invite is no longer there.")

        current = PartyMember.objects.filter(user=user).first()
        if current is not None:
            if current.party.members.count() > 1:
                raise SocialError("Leave your current party first.")
            # Alone in a party of one (they invited someone too): just move.
            _remove_member(current)

        party = Party.objects.select_for_update().get(pk=invite.party_id)
        _join(party, user)
        invite.delete()
    return "You joined the party!"


def delete_invite(user, invite_id):
    """Decline an invite you got, or cancel one sent from your party."""
    deleted, _ = (
        PartyInvite.objects
        .filter(Q(to_user=user) | Q(party_id=party_id_of(user)), id=invite_id)
        .delete()
    )
    if not deleted:
        raise SocialError("That invite is no longer there.")
    return "Invite removed."


def leave_party(user):
    with transaction.atomic():
        member = PartyMember.objects.filter(user=user).first()
        if member is None:
            raise SocialError("You aren't in a party.")
        _remove_member(member)
    return "You left the party."


def kick_member(user, member_id):
    """The leader (longest-standing member) can remove someone."""
    with transaction.atomic():
        members = list(PartyMember.objects.filter(party_id=party_id_of(user)))
        if not members or members[0].user_id != user.id:
            raise SocialError("Only the party leader can remove players.")
        member = next((m for m in members[1:] if m.user_id == member_id), None)
        if member is None:
            raise SocialError("That player isn't in your party.")
        _remove_member(member)
    return f"{member.user.username} was removed from the party."


# ----- The bonus -----

def party_bonus(base_points, mates):
    """Extra points for a run done together with `mates` party mates."""
    mates = min(mates, Party.MAX_SIZE - 1)
    return base_points * BONUS_PERCENT_PER_MATE * mates // 100


def _base_points(session):
    return session.points_earned - session.bonus_points - session.party_bonus_points


def _run_times(session):
    """(start, end) of a saved run. It can't have ended after it was saved."""
    end = session.started_at + timedelta(seconds=session.duration_seconds)
    return session.started_at, min(end, session.created_at)


def _shared_seconds(start, end, other_start, other_end):
    return max((min(end, other_end) - max(start, other_start)).total_seconds(), 0)


def _mate_runs(session):
    """Saved runs by party mates that may overlap with this run."""
    start, end = _run_times(session)
    return (
        WalkingSession.objects
        .filter(party_id=session.party_id, started_at__lt=end, created_at__gt=start)
        .exclude(user_id=session.user_id)
    )


def _mates_alongside(session):
    """Ids of the party mates who were out for enough of this run."""
    start, end = _run_times(session)
    needed = (end - start).total_seconds() * MIN_OVERLAP
    if needed <= 0:
        return set()
    shared = defaultdict(float)
    for other in _mate_runs(session).filter(distance__gte=MIN_MATE_DISTANCE_M):
        shared[other.user_id] += _shared_seconds(start, end, *_run_times(other))
    return {user_id for user_id, seconds in shared.items() if seconds >= needed}


def _update_bonus(session):
    """
    Work out a saved run's party bonus again and pay out what is new.
    A bonus never goes down, and points already paid are never paid twice.
    """
    mates = min(len(_mates_alongside(session)), Party.MAX_SIZE - 1)
    if mates <= session.party_mates:
        return
    extra = party_bonus(_base_points(session), mates) - session.party_bonus_points
    session.party_mates = mates
    session.party_bonus_points += extra
    session.points_earned += extra
    session.save(update_fields=["party_mates", "party_bonus_points", "points_earned"])
    UserActivity.objects.filter(user_id=session.user_id).update(
        total_points=F("total_points") + extra
    )


def award_party_bonuses(session):
    """
    Call once after a run is saved (inside the same transaction): pays this
    run's party bonus, and tops up mates who finished before this player.
    """
    if session.party_id is None or session.started_at is None:
        return
    _update_bonus(session)
    for mate_run in _mate_runs(session):
        _update_bonus(mate_run)


def _open_runs(party_id):
    """{user_id: SessionStart} for party members who are out right now."""
    oldest = timezone.now() - timedelta(seconds=MAX_SESSION_DURATION_S)
    starts = (
        SessionStart.objects
        .filter(party_id=party_id, started_at__gte=oldest)
        .select_related("user")
        .order_by("started_at")
    )
    return {s.user_id: s for s in starts}


def party_result(session):
    """
    The party part of a finished run's reward, or None without a party.

    `waiting_for` are mates who are still out and already overlap enough:
    `pending_points` is added once they have all finished.
    """
    if session.party_id is None or session.started_at is None:
        return None

    start, end = _run_times(session)
    needed = (end - start).total_seconds() * MIN_OVERLAP
    counted = _mates_alongside(session)
    waiting = [
        run.user.username
        for user_id, run in _open_runs(session.party_id).items()
        if user_id != session.user_id
        and user_id not in counted
        and needed > 0
        and _shared_seconds(start, end, run.started_at, end) >= needed
    ]
    possible = party_bonus(_base_points(session), session.party_mates + len(waiting))
    return {
        "mates": session.party_mates,
        "percent": BONUS_PERCENT_PER_MATE * session.party_mates,
        "bonus": session.party_bonus_points,
        "waiting_for": waiting,
        "pending_points": max(possible - session.party_bonus_points, 0),
    }


# ----- What the app shows -----

def pending_count(user):
    """Friend requests and party invites waiting for an answer."""
    return (
        Friendship.objects.filter(to_user=user, accepted=False).count()
        + PartyInvite.objects.filter(to_user=user).count()
    )


def party_overview(user):
    """The player's party, or None."""
    party_id = party_id_of(user)
    if party_id is None:
        return None

    members = list(
        PartyMember.objects.filter(party_id=party_id).select_related("user")
    )
    levels = _levels([m.user_id for m in members])
    running = _open_runs(party_id)
    leader_id = members[0].user_id
    return {
        "id": party_id,
        "you_are_leader": leader_id == user.id,
        "members": [
            {
                "user_id": m.user_id,
                "username": m.user.username,
                "level": levels.get(m.user_id, 1),
                "is_leader": m.user_id == leader_id,
                "is_you": m.user_id == user.id,
                "running": m.user_id in running,
            }
            for m in members
        ],
        "invited": [
            {"id": i.id, "user_id": i.to_user_id, "username": i.to_user.username}
            for i in PartyInvite.objects
            .filter(party_id=party_id).select_related("to_user").order_by("id")
        ],
        # The bonus if everyone in the party runs together
        "bonus_percent": BONUS_PERCENT_PER_MATE * (len(members) - 1),
    }


def _levels(user_ids):
    return dict(
        UserActivity.objects.filter(user_id__in=user_ids)
        .values_list("user_id", "level")
    )


def social_overview(user):
    """Everything the Party screen shows, in one response."""
    friends = list(friends_of(user))
    levels = _levels([f.id for f in friends])
    requests = (
        Friendship.objects
        .filter(Q(from_user=user) | Q(to_user=user), accepted=False)
        .select_related("from_user", "to_user")
        .order_by("id")
    )
    invites = (
        PartyInvite.objects
        .filter(to_user=user)
        .select_related("from_user")
        .prefetch_related("party__members__user")
        .order_by("id")
    )
    return {
        "party": party_overview(user),
        "invites": [
            {
                "id": i.id,
                "from": i.from_user.username,
                "members": [m.user.username for m in i.party.members.all()],
            }
            for i in invites
        ],
        "friends": [
            {"user_id": f.id, "username": f.username, "level": levels.get(f.id, 1)}
            for f in friends
        ],
        "incoming": [
            {"id": r.id, "username": r.from_user.username}
            for r in requests if r.to_user_id == user.id
        ],
        "outgoing": [
            {"id": r.id, "username": r.to_user.username}
            for r in requests if r.from_user_id == user.id
        ],
        "max_party_size": Party.MAX_SIZE,
        "percent_per_mate": BONUS_PERCENT_PER_MATE,
    }
