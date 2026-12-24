"""
Friends: requests by username, accepting, declining and removing.

One Friendship row covers both players. It starts as a request
(accepted=False) and becomes a friendship when the other player accepts.
"""
from django.contrib.auth.models import User
from django.db import IntegrityError, transaction
from django.db.models import Q

from .models import Friendship


class SocialError(Exception):
    """A friend or party rule was broken; the message is safe to show."""


def friendship_between(user_id, other_id):
    return Friendship.objects.filter(
        Q(from_user_id=user_id, to_user_id=other_id)
        | Q(from_user_id=other_id, to_user_id=user_id)
    )


def are_friends(user_id, other_id):
    return friendship_between(user_id, other_id).filter(accepted=True).exists()


def friends_of(user):
    """The player's friends (User objects), A to Z."""
    return (
        User.objects
        .filter(
            Q(friendships_received__from_user=user, friendships_received__accepted=True)
            | Q(friendships_sent__to_user=user, friendships_sent__accepted=True)
        )
        .distinct()
        .order_by("username")
    )


def find_player(username):
    """Look a player up by name, ignoring upper / lower case."""
    players = User.objects.filter(is_active=True)
    return (
        players.filter(username=username).first()
        or players.filter(username__iexact=username).first()
    )


def send_request(user, username):
    """
    Ask another player to be friends. If they already asked this player,
    that request is accepted instead. Returns a message for the player.
    """
    username = str(username or "").strip()
    if not username:
        raise SocialError("Enter a username.")

    other = find_player(username)
    if other is None:
        raise SocialError(f'There is no player called "{username}".')
    if other.id == user.id:
        raise SocialError("You can't add yourself as a friend.")

    with transaction.atomic():
        existing = friendship_between(user.id, other.id).select_for_update().first()
        if existing is not None:
            if existing.accepted:
                raise SocialError(f"You and {other.username} are already friends.")
            if existing.from_user_id == user.id:
                raise SocialError(f"You already sent {other.username} a request.")
            existing.accepted = True
            existing.save(update_fields=["accepted"])
            return f"You and {other.username} are now friends!"

        try:
            with transaction.atomic():
                Friendship.objects.create(from_user=user, to_user=other)
        except IntegrityError:      # they asked each other at the same moment
            raise SocialError("Something changed, please try again.")
    return f"Friend request sent to {other.username}."


def accept_request(user, request_id):
    """Only the player who received the request can accept it."""
    request = (
        Friendship.objects
        .select_related("from_user")
        .filter(id=request_id, to_user=user, accepted=False)
        .first()
    )
    if request is None:
        raise SocialError("That friend request is no longer there.")
    request.accepted = True
    request.save(update_fields=["accepted"])
    return f"You and {request.from_user.username} are now friends!"


def delete_request(user, request_id):
    """Decline a request you received, or cancel one you sent."""
    deleted, _ = (
        Friendship.objects
        .filter(Q(from_user=user) | Q(to_user=user), id=request_id, accepted=False)
        .delete()
    )
    if not deleted:
        raise SocialError("That friend request is no longer there.")
    return "Request removed."


def remove_friend(user, friend_id):
    """Stop being friends. A party they are both in is not affected."""
    deleted, _ = friendship_between(user.id, friend_id).filter(accepted=True).delete()
    if not deleted:
        raise SocialError("That player isn't in your friends list.")
    return "Friend removed."
