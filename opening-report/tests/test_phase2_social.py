"""Phase 2 social API tests: Public Profiles, Rating History, Filterable Game History,
Bulk PGN Export, Leaderboards, Player Search, and Friends/Following.

Tests mount ``profiles.router`` on an isolated FastAPI app backed by an in-memory
``FakeAccountService`` implementing the exact ``#110`` section 3 ``AccountService``
contract plus a real/stubbed ``PlayService`` for PGN export. Zero network or Jev
calls are made.
"""

from __future__ import annotations

import sys
from pathlib import Path
from typing import Any

import pytest
from fastapi import FastAPI, Request
from fastapi.testclient import TestClient

# Ensure opening-report/ is on sys.path whether pytest runs from repo root or opening-report/.
_OPENING_REPORT_DIR = Path(__file__).resolve().parent.parent
if str(_OPENING_REPORT_DIR) not in sys.path:
    sys.path.insert(0, str(_OPENING_REPORT_DIR))

import play_routes
import profiles
from play_service import PlayService


# ---------------------------------------------------------------------------
# In-memory FakeAccountService matching the #110 section 3 contract verbatim
# ---------------------------------------------------------------------------

class FakeAccountService:
    """In-memory test double implementing all AccountService helpers used by profiles.py."""

    def __init__(self) -> None:
        self.users: dict[str, dict[str, Any]] = {}
        self.by_username_lower: dict[str, str] = {}
        self.sessions: dict[str, str] = {}  # raw session token -> user_id
        self.follows: set[tuple[str, str]] = set()  # (follower_id, target_id)
        self.perf_ratings: dict[str, dict[str, dict[str, Any]]] = {}
        self.rating_history: dict[str, dict[str, list[dict[str, Any]]]] = {}
        self.user_games: dict[str, list[dict[str, Any]]] = {}

    def add_user(
        self,
        user_id: str,
        username: str,
        *,
        display_name: str | None = None,
        bio: str = "",
        country: str | None = None,
        title: str | None = None,
        created_at: int = 1700000000,
        last_seen_at: int = 1700010000,
    ) -> dict[str, Any]:
        doc = {
            "id": user_id,
            "username": username,
            "displayName": display_name or username,
            "bio": bio,
            "country": country,
            "title": title,
            "createdAt": created_at,
            "lastSeenAt": last_seen_at,
        }
        self.users[user_id] = doc
        self.by_username_lower[username.lower()] = user_id
        return doc

    def add_session(self, token: str, user_id: str) -> None:
        self.sessions[token] = user_id

    def get_user_by_session(self, token: str) -> dict[str, Any] | None:
        uid = self.sessions.get(token)
        return dict(self.users[uid]) if uid and uid in self.users else None

    def get_user_by_username(self, username: str) -> dict[str, Any] | None:
        uid = self.by_username_lower.get(username.lower())
        return dict(self.users[uid]) if uid and uid in self.users else None

    def get_user_by_id(self, user_id: str) -> dict[str, Any] | None:
        user = self.users.get(user_id)
        return dict(user) if user else None

    def search_users(self, query: str, limit: int = 15) -> list[dict[str, Any]]:
        prefix = query.strip().lower()
        matches = [
            dict(u)
            for u in self.users.values()
            if u["username"].lower().startswith(prefix)
        ]
        matches.sort(key=lambda u: u["username"].lower())
        return matches[:limit]

    def follow(self, follower_id: str, target_id: str) -> bool:
        if follower_id == target_id:
            raise ValueError("Cannot follow yourself")
        pair = (follower_id, target_id)
        if pair in self.follows:
            return False
        self.follows.add(pair)
        return True

    def unfollow(self, follower_id: str, target_id: str) -> bool:
        pair = (follower_id, target_id)
        if pair not in self.follows:
            return False
        self.follows.remove(pair)
        return True

    def is_following(self, follower_id: str, target_id: str) -> bool:
        return (follower_id, target_id) in self.follows

    def follow_counts(self, user_id: str) -> tuple[int, int]:
        followers = sum(1 for _, tgt in self.follows if tgt == user_id)
        following = sum(1 for flw, _ in self.follows if flw == user_id)
        return followers, following

    def list_following(self, user_id: str) -> list[dict[str, Any]]:
        target_ids = [tgt for flw, tgt in self.follows if flw == user_id]
        return [dict(self.users[tid]) for tid in target_ids if tid in self.users]

    def set_perf_rating(
        self,
        user_id: str,
        perf: str,
        *,
        rating: float,
        rd: float = 80.0,
        games: int = 10,
        wins: int = 6,
        losses: int = 3,
        draws: int = 1,
    ) -> None:
        self.perf_ratings.setdefault(user_id, {})[perf] = {
            "rating": rating,
            "rd": rd,
            "games": games,
            "wins": wins,
            "losses": losses,
            "draws": draws,
        }

    def get_perf_ratings(self, user_id: str) -> dict[str, dict[str, Any]]:
        return {k: dict(v) for k, v in self.perf_ratings.get(user_id, {}).items()}

    def add_rating_point(
        self,
        user_id: str,
        perf: str,
        *,
        ts: int,
        rating: float,
        match_id: str | None = None,
    ) -> None:
        self.rating_history.setdefault(user_id, {}).setdefault(perf, []).append({
            "ts": ts,
            "rating": rating,
            "matchId": match_id,
        })

    def get_rating_history(self, user_id: str) -> dict[str, list[dict[str, Any]]]:
        return {
            perf: [dict(pt) for pt in pts]
            for perf, pts in self.rating_history.get(user_id, {}).items()
        }

    def get_leaderboard(self, perf: str, limit: int = 50) -> list[dict[str, Any]]:
        rows: list[dict[str, Any]] = []
        for uid, perfs in self.perf_ratings.items():
            rec = perfs.get(perf)
            user = self.users.get(uid)
            if not rec or not user or rec.get("games", 0) <= 0:
                continue
            rows.append({
                "userId": uid,
                "username": user["username"],
                "displayName": user["displayName"],
                "rating": rec["rating"],
                "rd": rec["rd"],
                "games": rec["games"],
            })
        rows.sort(key=lambda r: (-float(r["rating"]), r["username"].lower()))
        return rows[:limit]

    def add_game(self, user_id: str, game: dict[str, Any]) -> None:
        self.user_games.setdefault(user_id, []).append(dict(game))

    def get_user_games(
        self,
        user_id: str,
        *,
        perf: str | None = None,
        rated: bool | None = None,
        outcome: str | None = None,
        variant: str | None = None,
        limit: int = 20,
        offset: int = 0,
    ) -> tuple[list[dict[str, Any]], int]:
        rows = list(self.user_games.get(user_id, []))
        if perf is not None:
            rows = [r for r in rows if r.get("perf") == perf]
        if rated is not None:
            rows = [r for r in rows if bool(r.get("rated")) is rated]
        if outcome is not None:
            rows = [r for r in rows if r.get("outcome") == outcome]
        if variant is not None:
            rows = [r for r in rows if r.get("variant") == variant]
        rows.sort(key=lambda r: int(r.get("finishedAt") or r.get("createdAt") or 0), reverse=True)
        total = len(rows)
        return rows[offset : offset + limit], total


class StubPlayService:
    """Minimal PlayService stub implementing match_to_pgn()."""

    def __init__(self, pgns: dict[str, str | Exception]) -> None:
        self.pgns = pgns

    def match_to_pgn(self, match_id: str) -> str | None:
        val = self.pgns.get(match_id)
        if isinstance(val, Exception):
            raise val
        return val


# ---------------------------------------------------------------------------
# Fixtures
# ---------------------------------------------------------------------------

@pytest.fixture
def social_env():
    accounts = FakeAccountService()
    accounts.add_user(
        "u-alice",
        "Alice",
        display_name="Alice GM",
        bio="Sicilian player",
        country="US",
        title="FM",
        created_at=1700000100,
        last_seen_at=1700099900,
    )
    accounts.add_user(
        "u-bob",
        "Bob",
        display_name="Bob Blitz",
        bio="Tactics fan",
        country="GB",
        created_at=1700000200,
        last_seen_at=1700088800,
    )
    accounts.add_user(
        "u-carol",
        "Carol",
        display_name="Carol960",
        created_at=1700000300,
        last_seen_at=1700077700,
    )
    accounts.add_user(
        "u-zara",
        "Zara",
        display_name="Zara Online",
        created_at=1700000400,
        last_seen_at=1700066600,
    )

    accounts.add_session("tok-alice", "u-alice")
    accounts.add_session("tok-bob", "u-bob")

    # Per-speed ratings (mix of provisional < 5 and established >= 5)
    accounts.set_perf_rating("u-alice", "blitz", rating=1842.6, rd=62.4, games=12, wins=8, losses=3, draws=1)
    accounts.set_perf_rating("u-alice", "bullet", rating=1710.2, rd=140.0, games=3, wins=2, losses=1, draws=0)
    accounts.set_perf_rating("u-alice", "chess960", rating=1620.0, rd=120.0, games=5, wins=3, losses=2, draws=0)
    accounts.set_perf_rating("u-bob", "blitz", rating=1920.0, rd=55.0, games=20, wins=15, losses=4, draws=1)
    accounts.set_perf_rating("u-carol", "blitz", rating=1650.0, rd=210.0, games=2, wins=1, losses=1, draws=0)
    accounts.set_perf_rating("u-zara", "blitz", rating=1780.0, rd=75.0, games=8, wins=5, losses=2, draws=1)

    # Rating history (intentionally out-of-order to verify chronological sorting)
    accounts.add_rating_point("u-alice", "blitz", ts=1700050000, rating=1842.6, match_id="m-2")
    accounts.add_rating_point("u-alice", "blitz", ts=1700010000, rating=1810.0, match_id="m-1")
    accounts.add_rating_point("u-alice", "bullet", ts=1700020000, rating=1710.2, match_id=None)

    # User games (mix of rated/casual, perfs, outcomes, variants)
    accounts.add_game("u-alice", {
        "matchId": "m-1",
        "opponentId": "u-bob",
        "opponentName": "Bob",
        "perf": "blitz",
        "variant": "standard",
        "rated": True,
        "color": "w",
        "result": "1-0",
        "outcome": "win",
        "movesCount": 34,
        "eco": "B20",
        "opening": "Sicilian Defense",
        "whiteRating": 1810,
        "blackRating": 1900,
        "createdAt": 1700010000,
        "finishedAt": 1700010600,
    })
    accounts.add_game("u-alice", {
        "matchId": "m-2",
        "opponentId": "u-carol",
        "opponentName": "Carol",
        "perf": "blitz",
        "variant": "standard",
        "rated": True,
        "color": "b",
        "result": "1/2-1/2",
        "outcome": "draw",
        "movesCount": 42,
        "eco": "C65",
        "opening": "Ruy Lopez: Berlin Defense",
        "whiteRating": 1650,
        "blackRating": 1843,
        "createdAt": 1700050000,
        "finishedAt": 1700050900,
    })
    accounts.add_game("u-alice", {
        "matchId": "m-3",
        "opponentId": "u-zara",
        "opponentName": "Zara",
        "perf": "chess960",
        "variant": "chess960",
        "rated": False,
        "color": "white",
        "result": "0-1",
        "outcome": "loss",
        "movesCount": 27,
        "eco": None,
        "opening": None,
        "whiteRating": 1620,
        "blackRating": 1700,
        "createdAt": 1700060000,
        "finishedAt": 1700060500,
    })
    accounts.add_game("u-alice", {
        "matchId": "m-missing",
        "opponentId": "u-bob",
        "opponentName": "Bob",
        "perf": "bullet",
        "variant": "standard",
        "rated": False,
        "color": "b",
        "result": "1-0",
        "outcome": "loss",
        "movesCount": 18,
        "eco": "C50",
        "opening": "Italian Game",
        "whiteRating": 1750,
        "blackRating": 1710,
        "createdAt": 1700005000,
        "finishedAt": 1700005200,
    })

    pgn_stub = StubPlayService({
        "m-1": '[Event "Chesswiz"]\n[White "Alice"]\n[Black "Bob"]\n[Result "1-0"]\n\n1. e4 c5 1-0\n',
        "m-2": '[Event "Chesswiz"]\r\n[White "Carol"]\r\n[Black "Alice"]\r\n[Result "1/2-1/2"]\r\n\r\n1. e4 e5 1/2-1/2\r\n',
        "m-3": '[Event "Chesswiz"]\n[Variant "chess960"]\n[Result "0-1"]\n\n1. d4 d5 0-1\n',
        "m-missing": None,
    })

    online_ids: set[str] = {"u-alice", "u-zara"}
    active_matches: dict[str, str] = {"u-alice": "live-match-1", "u-zara": "live-match-9"}

    profiles.attach_profile_services(
        play_service=pgn_stub,
        account_service=accounts,
        is_online_fn=lambda uid: uid in online_ids,
        active_match_fn=lambda uid: active_matches.get(uid),
    )

    app = FastAPI()
    app.include_router(profiles.router)
    client = TestClient(app)

    yield {
        "app": app,
        "client": client,
        "accounts": accounts,
        "play_service": pgn_stub,
        "online_ids": online_ids,
        "active_matches": active_matches,
    }

    profiles.reset_profile_services()


# ---------------------------------------------------------------------------
# 1. Service unavailable (503) guard
# ---------------------------------------------------------------------------

class TestServiceUnavailableGuard:
    @pytest.mark.parametrize(
        "method,path",
        [
            ("GET", "/api/users/search?q=al"),
            ("GET", "/api/users/Alice"),
            ("GET", "/api/users/Alice/rating-history"),
            ("GET", "/api/users/Alice/games"),
            ("GET", "/api/users/Alice/games/pgn"),
            ("POST", "/api/users/Alice/follow"),
            ("DELETE", "/api/users/Alice/follow"),
            ("GET", "/api/social/following"),
            ("GET", "/api/leaderboard"),
            ("GET", "/api/leaderboard/blitz"),
        ],
    )
    def test_all_endpoints_return_503_when_account_service_missing(self, method: str, path: str):
        profiles.reset_profile_services()
        app = FastAPI()
        app.include_router(profiles.router)
        client = TestClient(app)

        resp = client.request(method, path)
        assert resp.status_code == 503


# ---------------------------------------------------------------------------
# 2. Public User Profile (GET /api/users/{username})
# ---------------------------------------------------------------------------

def _cookie_headers(
    cookies: dict[str, str],
    extra: dict[str, str] | None = None,
) -> dict[str, str]:
    headers = {"Cookie": "; ".join(f"{k}={v}" for k, v in cookies.items())}
    if extra:
        headers.update(extra)
    return headers


class TestUserProfile:
    def test_profile_lookup_complete_shape_and_perfs(self, social_env):
        client = social_env["client"]
        resp = client.get("/api/users/alice")  # case-insensitive lookup
        assert resp.status_code == 200
        data = resp.json()

        assert data["id"] == "u-alice"
        assert data["username"] == "Alice"
        assert data["displayName"] == "Alice GM"
        assert data["bio"] == "Sicilian player"
        assert data["country"] == "US"
        assert data["title"] == "FM"
        assert data["createdAt"] == 1700000100
        assert data["lastSeenAt"] == 1700099900
        assert data["online"] is True
        assert data["currentMatchId"] == "live-match-1"
        assert data["followersCount"] == 0
        assert data["followingCount"] == 0
        assert data["isFollowing"] is False

        # All 6 perf categories always present with provisional = (games < 5)
        assert set(data["perfs"].keys()) == set(profiles.VALID_PERFS)
        assert data["perfs"]["blitz"] == {
            "rating": 1843,
            "rd": 62,
            "games": 12,
            "wins": 8,
            "losses": 3,
            "draws": 1,
            "provisional": False,
        }
        assert data["perfs"]["bullet"]["games"] == 3
        assert data["perfs"]["bullet"]["provisional"] is True
        assert data["perfs"]["chess960"]["games"] == 5
        assert data["perfs"]["chess960"]["provisional"] is False
        assert data["perfs"]["rapid"] == {
            "rating": 1500,
            "rd": 350,
            "games": 0,
            "wins": 0,
            "losses": 0,
            "draws": 0,
            "provisional": True,
        }

        # Counts reflect all indexed games (both rated and casual)
        assert data["counts"] == {
            "all": 4,
            "rated": 2,
            "win": 1,
            "loss": 2,
            "draw": 1,
        }

    def test_profile_counts_fallback_to_perfs_when_no_indexed_games(self, social_env):
        client = social_env["client"]
        resp = client.get("/api/users/Bob")
        assert resp.status_code == 200
        data = resp.json()
        assert data["online"] is False
        assert data["currentMatchId"] is None
        assert data["counts"] == {
            "all": 20,
            "rated": 20,
            "win": 15,
            "loss": 4,
            "draw": 1,
        }

    def test_profile_unknown_user_returns_404(self, social_env):
        client = social_env["client"]
        resp = client.get("/api/users/does_not_exist")
        assert resp.status_code == 404

    def test_profile_is_following_for_authenticated_viewer_and_ignores_stale_guest(self, social_env):
        client = social_env["client"]
        accounts = social_env["accounts"]
        accounts.follow("u-bob", "u-alice")

        # Authenticated Bob sees isFollowing = True
        resp = client.get("/api/users/Alice", headers=_cookie_headers({"cw_session": "tok-bob"}))
        assert resp.status_code == 200
        data = resp.json()
        assert data["isFollowing"] is True
        assert data["followersCount"] == 1

        # Alice viewing her own profile always gets isFollowing = False
        own = client.get("/api/users/Alice", headers=_cookie_headers({"cw_session": "tok-alice"}))
        assert own.status_code == 200
        assert own.json()["isFollowing"] is False

        # Public profile remains 200 even if client sends an invalid guest token
        stale = client.get("/api/users/Alice", headers={"X-Play-Guest-Token": "invalid.token"})
        assert stale.status_code == 200
        assert stale.json()["isFollowing"] is False

    def test_profile_handles_snake_case_account_service_payloads_and_no_callbacks(self, social_env):
        accounts = social_env["accounts"]
        accounts.users["u-snake"] = {
            "id": "u-snake",
            "username": "SnakeUser",
            "display_name": "Snake Display",
            "bio": "snake bio",
            "country": "DE",
            "title": "NM",
            "created_at": 1700001000,
            "last_seen_at": 1700002000,
        }
        accounts.by_username_lower["snakeuser"] = "u-snake"
        accounts.perf_ratings["u-snake"] = {
            "rapid": {"r": 1777.4, "rd": 91.2, "games": 7, "win": 4, "loss": 2, "draw": 1},
        }
        accounts.user_games["u-snake"] = [{
            "match_id": "ms-1",
            "opponent_id": "u-alice",
            "opponent_name": "Alice",
            "perf": "rapid",
            "variant": "standard",
            "rated": True,
            "color": "black",
            "result": "0-1",
            "outcome": "win",
            "moves_count": 31,
            "eco": "B10",
            "opening": "Caro-Kann Defense",
            "white_rating": 1800,
            "black_rating": 1777,
            "created_at": 1700001500,
            "finished_at": 1700001900,
        }]
        accounts.rating_history["u-snake"] = {
            "rapid": [{"recorded_at": 1700001900, "rating": 1777.4, "match_id": "ms-1"}],
        }

        profiles.attach_profile_services(
            play_service=None,
            account_service=accounts,
            is_online_fn=None,
            active_match_fn=None,
        )

        client = social_env["client"]
        prof = client.get("/api/users/SnakeUser")
        assert prof.status_code == 200
        pdata = prof.json()
        assert pdata["displayName"] == "Snake Display"
        assert pdata["createdAt"] == 1700001000
        assert pdata["lastSeenAt"] == 1700002000
        assert pdata["online"] is False
        assert pdata["currentMatchId"] is None
        assert pdata["perfs"]["rapid"] == {
            "rating": 1777,
            "rd": 91,
            "games": 7,
            "wins": 4,
            "losses": 2,
            "draws": 1,
            "provisional": False,
        }

        hist = client.get("/api/users/SnakeUser/rating-history")
        assert hist.status_code == 200
        assert hist.json()["perfs"]["rapid"] == [
            {"ts": 1700001900, "rating": 1777, "matchId": "ms-1"}
        ]

        games = client.get("/api/users/SnakeUser/games")
        assert games.status_code == 200
        assert games.json()["games"][0]["matchId"] == "ms-1"
        assert games.json()["games"][0]["color"] == "b"
        assert games.json()["games"][0]["movesCount"] == 31
        assert games.json()["games"][0]["whiteRating"] == 1800
        assert games.json()["games"][0]["blackRating"] == 1777


# ---------------------------------------------------------------------------
# 3. Rating History (GET /api/users/{username}/rating-history)
# ---------------------------------------------------------------------------

class TestRatingHistory:
    def test_rating_history_format_and_chronological_sort(self, social_env):
        client = social_env["client"]
        resp = client.get("/api/users/alice/rating-history")
        assert resp.status_code == 200
        data = resp.json()

        assert data["username"] == "Alice"
        assert set(data["perfs"].keys()) == set(profiles.VALID_PERFS)
        assert data["perfs"]["blitz"] == [
            {"ts": 1700010000, "rating": 1810, "matchId": "m-1"},
            {"ts": 1700050000, "rating": 1843, "matchId": "m-2"},
        ]
        assert data["perfs"]["bullet"] == [
            {"ts": 1700020000, "rating": 1710, "matchId": None},
        ]
        assert data["perfs"]["classical"] == []

    def test_rating_history_unknown_user_returns_404(self, social_env):
        resp = social_env["client"].get("/api/users/nobody/rating-history")
        assert resp.status_code == 404


# ---------------------------------------------------------------------------
# 4. Filterable & Paginated Game Archive (GET /api/users/{username}/games)
# ---------------------------------------------------------------------------

class TestUserGames:
    def test_games_pagination_and_empty_filter_params(self, social_env):
        client = social_env["client"]
        resp = client.get("/api/users/Alice/games?perf=&rated=&outcome=&variant=&limit=2&offset=0")
        assert resp.status_code == 200
        data = resp.json()
        assert data["total"] == 4
        assert len(data["games"]) == 2
        assert [g["matchId"] for g in data["games"]] == ["m-3", "m-2"]
        # Color normalized to 'w'/'b'
        assert data["games"][0]["color"] == "w"
        assert data["games"][1]["color"] == "b"

        page2 = client.get("/api/users/Alice/games?limit=2&offset=2")
        assert page2.status_code == 200
        assert page2.json()["total"] == 4
        assert [g["matchId"] for g in page2.json()["games"]] == ["m-1", "m-missing"]

    def test_games_filters_perf_rated_outcome_variant(self, social_env):
        client = social_env["client"]

        r_blitz = client.get("/api/users/Alice/games?perf=blitz")
        assert r_blitz.status_code == 200
        assert r_blitz.json()["total"] == 2
        assert {g["matchId"] for g in r_blitz.json()["games"]} == {"m-1", "m-2"}

        r_rated = client.get("/api/users/Alice/games?rated=true")
        assert r_rated.status_code == 200
        assert r_rated.json()["total"] == 2

        r_casual = client.get("/api/users/Alice/games?rated=false")
        assert r_casual.status_code == 200
        assert r_casual.json()["total"] == 2
        assert {g["matchId"] for g in r_casual.json()["games"]} == {"m-3", "m-missing"}

        r_win = client.get("/api/users/Alice/games?outcome=win")
        assert r_win.status_code == 200
        assert [g["matchId"] for g in r_win.json()["games"]] == ["m-1"]

        r_960 = client.get("/api/users/Alice/games?variant=chess960&outcome=loss")
        assert r_960.status_code == 200
        assert [g["matchId"] for g in r_960.json()["games"]] == ["m-3"]

    def test_games_limit_clamping_and_invalid_filters(self, social_env):
        client = social_env["client"]
        accounts = social_env["accounts"]

        # Seed 115 games for Carol to test 100-item cap
        for i in range(115):
            accounts.add_game("u-carol", {
                "matchId": f"cm-{i}",
                "opponentId": "u-bob",
                "opponentName": "Bob",
                "perf": "blitz",
                "variant": "standard",
                "rated": True,
                "color": "w",
                "result": "1-0",
                "outcome": "win",
                "movesCount": 20,
                "createdAt": 1700000000 + i,
                "finishedAt": 1700000010 + i,
            })

        capped = client.get("/api/users/Carol/games?limit=500&offset=-5")
        assert capped.status_code == 200
        assert capped.json()["total"] == 115
        assert len(capped.json()["games"]) == 100

        min_clamped = client.get("/api/users/Carol/games?limit=0")
        assert min_clamped.status_code == 200
        assert len(min_clamped.json()["games"]) == 1

        assert client.get("/api/users/Alice/games?perf=ultrabullet").status_code == 400
        assert client.get("/api/users/Alice/games?rated=maybe").status_code == 400
        assert client.get("/api/users/Alice/games?outcome=aborted").status_code == 400
        assert client.get("/api/users/Alice/games?variant=racingkings").status_code == 400
        assert client.get("/api/users/unknown/games").status_code == 404


# ---------------------------------------------------------------------------
# 5. Bulk PGN Export & Filename Safety (GET /api/users/{username}/games/pgn)
# ---------------------------------------------------------------------------

class TestBulkPgnExport:
    def test_bulk_pgn_download_skips_missing_and_erroring_matches(self, social_env):
        client = social_env["client"]
        # Add an exception-throwing match to prove graceful skipping
        social_env["play_service"].pgns["m-boom"] = RuntimeError("corrupt pgn")
        social_env["accounts"].add_game("u-alice", {
            "matchId": "m-boom",
            "opponentId": "u-bob",
            "opponentName": "Bob",
            "perf": "blitz",
            "variant": "standard",
            "rated": False,
            "color": "w",
            "result": "1-0",
            "outcome": "win",
            "movesCount": 10,
            "createdAt": 1700090000,
            "finishedAt": 1700090010,
        })

        resp = client.get("/api/users/Alice/games/pgn?limit=50")
        assert resp.status_code == 200
        assert resp.headers["content-type"].startswith("text/plain")
        assert "charset=utf-8" in resp.headers["content-type"].lower()
        assert resp.headers["content-disposition"] == 'attachment; filename="Alice-games.pgn"'

        text = resp.text
        assert "\r" not in text
        assert '[Variant "chess960"]' in text
        assert '[White "Carol"]' in text
        assert '[White "Alice"]' in text
        assert text.endswith("\n")
        # 3 valid games (m-3, m-2, m-1); m-missing and m-boom cleanly skipped
        assert text.count('[Event "Chesswiz"]') == 3

    def test_bulk_pgn_filename_sanitization_prevents_header_injection(self, social_env):
        accounts = social_env["accounts"]
        client = social_env["client"]

        # Register a mock user record containing CRLF/quote injection characters
        evil_name = 'evil"\r\nX-Injected: pwned'
        accounts.users["u-evil"] = {
            "id": "u-evil",
            "username": evil_name,
            "displayName": "Evil",
            "bio": "",
            "country": None,
            "title": None,
            "createdAt": 1700000000,
            "lastSeenAt": 1700000000,
        }
        accounts.by_username_lower["eviluser"] = "u-evil"

        resp = client.get("/api/users/eviluser/games/pgn")
        assert resp.status_code == 200
        assert "x-injected" not in {k.lower() for k in resp.headers}
        cd = resp.headers["content-disposition"]
        assert "\r" not in cd and "\n" not in cd
        assert cd == 'attachment; filename="evil-games.pgn"'

        # Verify pure-symbol username falls back to "player-games.pgn"
        accounts.users["u-sym"] = {
            "id": "u-sym",
            "username": '../../../etc/passwd',
            "displayName": "Sym",
            "bio": "",
            "country": None,
            "title": None,
            "createdAt": 1700000000,
            "lastSeenAt": 1700000000,
        }
        accounts.by_username_lower["symuser"] = "u-sym"
        resp2 = client.get("/api/users/symuser/games/pgn")
        assert resp2.status_code == 200
        assert resp2.headers["content-disposition"] == 'attachment; filename="player-games.pgn"'

    def test_bulk_pgn_with_real_play_service_match_to_pgn(self, social_env):
        real_ps = PlayService()
        seek = real_ps.create_seek(
            {"id": "u-alice", "name": "Alice", "rating": 1800},
            {"timeControl": {"baseSeconds": 180, "incrementSeconds": 2, "kind": "blitz"}},
        )
        match = real_ps.accept_seek({"id": "u-bob", "name": "Bob", "rating": 1900}, seek["id"])
        real_ps.submit_move(match["white"], match["id"], "e2e4")
        real_ps.submit_move(match["black"], match["id"], "e7e5")
        real_ps.resign(match["black"], match["id"])

        accounts = social_env["accounts"]
        accounts.user_games["u-alice"] = [{
            "matchId": match["id"],
            "opponentId": "u-bob",
            "opponentName": "Bob",
            "perf": "blitz",
            "variant": "standard",
            "rated": False,
            "color": "w",
            "result": "1-0",
            "outcome": "win",
            "movesCount": 2,
            "createdAt": 1700000000,
            "finishedAt": 1700000050,
        }]
        profiles.attach_profile_services(
            play_service=real_ps,
            account_service=accounts,
            is_online_fn=lambda uid: False,
            active_match_fn=lambda uid: None,
        )

        resp = social_env["client"].get("/api/users/Alice/games/pgn?limit=10")
        assert resp.status_code == 200
        assert "1. e4 e5 1-0" in resp.text
        assert '[TimeControl "180+2"]' in resp.text

    def test_bulk_pgn_empty_archive_and_filters(self, social_env):
        client = social_env["client"]
        empty = client.get("/api/users/Bob/games/pgn")
        assert empty.status_code == 200
        assert empty.text == ""
        assert empty.headers["content-disposition"] == 'attachment; filename="Bob-games.pgn"'

        filtered = client.get("/api/users/Alice/games/pgn?perf=blitz&rated=true&limit=1")
        assert filtered.status_code == 200
        assert filtered.text.count('[Event "Chesswiz"]') == 1
        assert '[White "Carol"]' in filtered.text

        assert client.get("/api/users/Alice/games/pgn?perf=invalid").status_code == 400

    def test_bulk_pgn_unknown_user_returns_404(self, social_env):
        assert social_env["client"].get("/api/users/nope/games/pgn").status_code == 404


# ---------------------------------------------------------------------------
# 6. Follow / Unfollow + Auth + CSRF + Self-Follow Guard
# ---------------------------------------------------------------------------

class TestFollowUnfollow:
    def test_follow_and_unfollow_with_cookie_and_csrf(self, social_env):
        client = social_env["client"]
        hdrs = _cookie_headers({"cw_session": "tok-bob", "cw_csrf": "csrf-xyz"}, {"X-CW-CSRF": "csrf-xyz"})

        r1 = client.post("/api/users/Alice/follow", headers=hdrs)
        assert r1.status_code == 200
        assert r1.json() == {"following": True, "followersCount": 1}

        # Idempotent repeat follow
        r2 = client.post("/api/users/Alice/follow", headers=hdrs)
        assert r2.status_code == 200
        assert r2.json() == {"following": True, "followersCount": 1}

        # Unfollow
        r3 = client.delete("/api/users/Alice/follow", headers=hdrs)
        assert r3.status_code == 200
        assert r3.json() == {"following": False, "followersCount": 0}

        # Idempotent repeat unfollow
        r4 = client.delete("/api/users/Alice/follow", headers=hdrs)
        assert r4.status_code == 200
        assert r4.json() == {"following": False, "followersCount": 0}

    def test_follow_rejects_missing_or_mismatched_csrf_and_bad_origin(self, social_env):
        client = social_env["client"]

        # Missing X-CW-CSRF header
        r_no_hdr = client.post(
            "/api/users/Alice/follow",
            headers=_cookie_headers({"cw_session": "tok-bob", "cw_csrf": "csrf-xyz"}),
        )
        assert r_no_hdr.status_code == 403

        # Wrong X-CW-CSRF header on DELETE
        r_bad_hdr = client.delete(
            "/api/users/Alice/follow",
            headers=_cookie_headers(
                {"cw_session": "tok-bob", "cw_csrf": "csrf-xyz"},
                {"X-CW-CSRF": "wrong"},
            ),
        )
        assert r_bad_hdr.status_code == 403

        # Cross-origin Origin rejected
        r_bad_origin = client.post(
            "/api/users/Alice/follow",
            headers=_cookie_headers(
                {"cw_session": "tok-bob", "cw_csrf": "csrf-xyz"},
                {"X-CW-CSRF": "csrf-xyz", "Origin": "https://evil.example"},
            ),
        )
        assert r_bad_origin.status_code == 403

        # HTTPS reverse-proxy origin accepted; HTTP downgrade rejected
        r_https_ok = client.post(
            "/api/users/Alice/follow",
            headers=_cookie_headers(
                {"cw_session": "tok-bob", "cw_csrf": "csrf-xyz"},
                {
                    "X-CW-CSRF": "csrf-xyz",
                    "X-Forwarded-Proto": "https",
                    "X-Forwarded-Host": "play.chesswizapp.com",
                    "Origin": "https://play.chesswizapp.com",
                },
            ),
        )
        assert r_https_ok.status_code == 200

        r_http_downgrade = client.delete(
            "/api/users/Alice/follow",
            headers=_cookie_headers(
                {"cw_session": "tok-bob", "cw_csrf": "csrf-xyz"},
                {
                    "X-CW-CSRF": "csrf-xyz",
                    "X-Forwarded-Proto": "https",
                    "X-Forwarded-Host": "play.chesswizapp.com",
                    "Origin": "http://play.chesswizapp.com",
                },
            ),
        )
        assert r_http_downgrade.status_code == 403

        # Same-host Origin accepted
        r_same_origin = client.post(
            "/api/users/Alice/follow",
            headers=_cookie_headers(
                {"cw_session": "tok-bob", "cw_csrf": "csrf-xyz"},
                {"X-CW-CSRF": "csrf-xyz", "Origin": "http://testserver"},
            ),
        )
        assert r_same_origin.status_code == 200

    def test_self_follow_rejected_with_400(self, social_env):
        client = social_env["client"]
        hdrs = _cookie_headers({"cw_session": "tok-alice", "cw_csrf": "csrf-a"}, {"X-CW-CSRF": "csrf-a"})

        r_post = client.post("/api/users/Alice/follow", headers=hdrs)
        assert r_post.status_code == 400

        r_del = client.delete("/api/users/Alice/follow", headers=hdrs)
        assert r_del.status_code == 400

    def test_follow_requires_authenticated_non_guest_account(self, social_env):
        client = social_env["client"]
        guest = play_routes.mint_guest()

        # Anonymous -> 401
        assert client.post("/api/users/Alice/follow").status_code == 401
        assert client.delete("/api/users/Alice/follow").status_code == 401

        # Signed guest -> 401
        assert (
            client.post(
                "/api/users/Alice/follow",
                headers={"X-Play-Guest-Token": guest["guestToken"]},
            ).status_code
            == 401
        )

        # Unknown target user -> 404 (when authenticated)
        r_404 = client.post(
            "/api/users/unknown_target/follow",
            headers=_cookie_headers({"cw_session": "tok-bob", "cw_csrf": "c1"}, {"X-CW-CSRF": "c1"}),
        )
        assert r_404.status_code == 404

    def test_follow_works_with_bearer_request_state_without_csrf(self, social_env):
        app = FastAPI()

        @app.middleware("http")
        async def inject_oidc_user(request: Request, call_next):
            request.state.user = {"sub": "u-bob", "username": "Bob", "isGuest": False}
            return await call_next(request)

        app.include_router(profiles.router)
        client = TestClient(app)

        resp = client.post(
            "/api/users/Alice/follow",
            headers={"Authorization": "Bearer fake-oidc-jwt"},
        )
        assert resp.status_code == 200
        assert resp.json() == {"following": True, "followersCount": 1}

    def test_follow_rejects_forged_double_submit_when_session_binds_csrf(self, social_env):
        accounts = social_env["accounts"]
        # Expose get_session returning (user, server_csrf, session_hash) like real AccountService
        accounts.get_session = lambda tok: (  # type: ignore[attr-defined]
            (dict(accounts.users["u-bob"]), "server-bound-csrf", "hash-1")
            if tok == "tok-bob"
            else None
        )
        client = social_env["client"]

        # Attacker sets matching cookie+header with a forged token != server_csrf -> 403
        forged = client.post(
            "/api/users/Alice/follow",
            headers=_cookie_headers(
                {"cw_session": "tok-bob", "cw_csrf": "forged-token"},
                {"X-CW-CSRF": "forged-token"},
            ),
        )
        assert forged.status_code == 403

        # Legitimate server-bound CSRF token succeeds -> 200
        ok = client.post(
            "/api/users/Alice/follow",
            headers=_cookie_headers(
                {"cw_session": "tok-bob", "cw_csrf": "server-bound-csrf"},
                {"X-CW-CSRF": "server-bound-csrf"},
            ),
        )
        assert ok.status_code == 200
        assert ok.json() == {"following": True, "followersCount": 1}


# ---------------------------------------------------------------------------
# 7. Following List (GET /api/social/following)
# ---------------------------------------------------------------------------

class TestFollowingList:
    def test_following_requires_auth_and_rejects_guest(self, social_env):
        client = social_env["client"]
        guest = play_routes.mint_guest()

        assert client.get("/api/social/following").status_code == 401
        assert (
            client.get(
                "/api/social/following",
                headers={"X-Play-Guest-Token": guest["guestToken"]},
            ).status_code
            == 401
        )

    def test_following_sorted_online_first_then_username(self, social_env):
        client = social_env["client"]
        accounts = social_env["accounts"]

        # Bob follows Carol (offline), Zara (online), Alice (online), plus add Aaron (offline)
        accounts.add_user("u-aaron", "Aaron", display_name="Aaron Offline")
        accounts.set_perf_rating("u-aaron", "blitz", rating=1555.0, rd=100.0, games=6)

        accounts.follow("u-bob", "u-carol")
        accounts.follow("u-bob", "u-zara")
        accounts.follow("u-bob", "u-alice")
        accounts.follow("u-bob", "u-aaron")

        resp = client.get("/api/social/following", headers=_cookie_headers({"cw_session": "tok-bob"}))
        assert resp.status_code == 200
        items = resp.json()["following"]

        # Online first (Alice, Zara), then offline alphabetical (Aaron, Carol)
        assert [it["username"] for it in items] == ["Alice", "Zara", "Aaron", "Carol"]
        assert items[0] == {
            "id": "u-alice",
            "username": "Alice",
            "displayName": "Alice GM",
            "online": True,
            "currentMatchId": "live-match-1",
            "blitzRating": 1843,
        }
        assert items[1]["online"] is True
        assert items[1]["currentMatchId"] == "live-match-9"
        assert items[1]["blitzRating"] == 1780
        assert items[2]["online"] is False
        assert items[2]["currentMatchId"] is None
        assert items[2]["blitzRating"] == 1555
        assert items[3]["online"] is False
        assert items[3]["blitzRating"] == 1650


# ---------------------------------------------------------------------------
# 8. Player Search (GET /api/users/search?q=...)
# ---------------------------------------------------------------------------

class TestPlayerSearch:
    def test_search_empty_short_and_prefix_match(self, social_env):
        client = social_env["client"]

        assert client.get("/api/users/search").json() == {"users": []}
        assert client.get("/api/users/search?q=").json() == {"users": []}
        assert client.get("/api/users/search?q=%20%20").json() == {"users": []}
        assert client.get("/api/users/search?q=a").json() == {"users": []}
        assert client.get(f"/api/users/search?q={'a' * 65}").json() == {"users": []}

        resp = client.get("/api/users/search?q=al")
        assert resp.status_code == 200
        assert resp.json() == {
            "users": [
                {
                    "id": "u-alice",
                    "username": "Alice",
                    "displayName": "Alice GM",
                    "online": True,
                    "blitzRating": 1843,
                }
            ]
        }

    def test_search_enforces_max_15_cap(self, social_env):
        accounts = social_env["accounts"]
        client = social_env["client"]

        for i in range(25):
            accounts.add_user(f"u-pl-{i:02d}", f"Player{i:02d}")

        resp = client.get("/api/users/search?q=player&limit=50")
        assert resp.status_code == 200
        users = resp.json()["users"]
        assert len(users) == 15
        assert users[0]["username"] == "Player00"
        assert users[0]["blitzRating"] == 1500


# ---------------------------------------------------------------------------
# 9. Leaderboards (GET /api/leaderboard & GET /api/leaderboard/{perf})
# ---------------------------------------------------------------------------

class TestLeaderboards:
    def test_leaderboard_overview_all_6_perfs_and_top_10_cap(self, social_env):
        accounts = social_env["accounts"]
        client = social_env["client"]

        # Seed 15 players in rapid to verify overview caps at 10
        for i in range(15):
            uid = f"u-rapid-{i:02d}"
            accounts.add_user(uid, f"RapidUser{i:02d}")
            accounts.set_perf_rating(uid, "rapid", rating=1600 + i * 20, rd=65, games=10)

        resp = client.get("/api/leaderboard")
        assert resp.status_code == 200
        perfs = resp.json()["perfs"]
        assert set(perfs.keys()) == set(profiles.VALID_PERFS)

        assert len(perfs["rapid"]) == 10
        assert perfs["rapid"][0]["rank"] == 1
        assert perfs["rapid"][0]["username"] == "RapidUser14"
        assert perfs["rapid"][0]["rating"] == 1880
        assert perfs["rapid"][9]["rank"] == 10

        blitz = perfs["blitz"]
        assert [p["username"] for p in blitz] == ["Bob", "Alice", "Zara", "Carol"]
        assert blitz[0] == {
            "rank": 1,
            "userId": "u-bob",
            "username": "Bob",
            "displayName": "Bob Blitz",
            "rating": 1920,
            "rd": 55,
            "games": 20,
            "provisional": False,
            "online": False,
        }
        assert blitz[1]["online"] is True
        assert blitz[3]["provisional"] is True  # Carol has 2 games (< 5)

    def test_leaderboard_per_perf_limit_and_invalid_perf_400(self, social_env):
        client = social_env["client"]

        r_blitz = client.get("/api/leaderboard/blitz?limit=2")
        assert r_blitz.status_code == 200
        body = r_blitz.json()
        assert body["perf"] == "blitz"
        assert len(body["players"]) == 2
        assert [p["username"] for p in body["players"]] == ["Bob", "Alice"]

        # Case normalization & valid perf categories
        for perf in profiles.VALID_PERFS:
            r = client.get(f"/api/leaderboard/{perf}?limit=200")
            assert r.status_code == 200
            assert r.json()["perf"] == perf

        # Invalid perf returns 400
        assert client.get("/api/leaderboard/ultrabullet").status_code == 400
        assert client.get("/api/leaderboard/racingkings").status_code == 400


# ---------------------------------------------------------------------------
# 10. Real AccountService + PlayService + profiles.router integration test
# ---------------------------------------------------------------------------

class TestRealAccountServiceIntegration:
    def test_end_to_end_with_real_account_service_and_play_service(self, tmp_path):
        import accounts as accounts_mod

        db_file = tmp_path / "phase2_social_int.db"
        acct = accounts_mod.AccountService(database_url=f"sqlite:///{db_file}")
        real_ps = PlayService()
        try:
            alice, alice_tok, alice_csrf = acct.register("AliceInt", "Str0ngPass!1")
            bob, bob_tok, bob_csrf = acct.register("BobInt", "Str0ngPass!2")

            # Play a real match via PlayService and record rated match + user games in AccountService
            seek = real_ps.create_seek(
                {"id": alice["id"], "name": alice["username"], "rating": 1500},
                {"timeControl": {"baseSeconds": 180, "incrementSeconds": 2, "kind": "blitz"}},
            )
            match = real_ps.accept_seek(
                {"id": bob["id"], "name": bob["username"], "rating": 1500},
                seek["id"],
            )
            real_ps.submit_move(match["white"], match["id"], "e2e4")
            real_ps.submit_move(match["black"], match["id"], "c7c5")
            real_ps.resign(match["black"], match["id"])

            white_id = match["white"]["id"]
            black_id = match["black"]["id"]
            acct.record_rated_match(
                white_id=white_id,
                black_id=black_id,
                score_white=1.0,
                perf="blitz",
                match_id=match["id"],
                recorded_at=1700500000,
            )
            acct.record_user_games([
                {
                    "matchId": match["id"],
                    "userId": white_id,
                    "opponentId": black_id,
                    "opponentName": match["black"]["name"],
                    "perf": "blitz",
                    "variant": "standard",
                    "rated": True,
                    "color": "w",
                    "result": "1-0",
                    "outcome": "win",
                    "movesCount": 2,
                    "eco": "B20",
                    "opening": "Sicilian Defense",
                    "whiteRating": 1500,
                    "blackRating": 1500,
                    "createdAt": 1700500000,
                    "finishedAt": 1700500100,
                },
                {
                    "matchId": match["id"],
                    "userId": black_id,
                    "opponentId": white_id,
                    "opponentName": match["white"]["name"],
                    "perf": "blitz",
                    "variant": "standard",
                    "rated": True,
                    "color": "b",
                    "result": "1-0",
                    "outcome": "loss",
                    "movesCount": 2,
                    "eco": "B20",
                    "opening": "Sicilian Defense",
                    "whiteRating": 1500,
                    "blackRating": 1500,
                    "createdAt": 1700500000,
                    "finishedAt": 1700500100,
                },
            ])

            online_set = {alice["id"]}
            profiles.attach_profile_services(
                play_service=real_ps,
                account_service=acct,
                is_online_fn=lambda uid: uid in online_set,
                active_match_fn=lambda uid: "active-m1" if uid == alice["id"] else None,
            )
            app = FastAPI()
            app.include_router(profiles.router)
            client = TestClient(app)

            # Follow with real session + server-bound CSRF
            bob_hdrs = _cookie_headers(
                {"cw_session": bob_tok, "cw_csrf": bob_csrf},
                {"X-CW-CSRF": bob_csrf},
            )
            assert client.post("/api/users/AliceInt/follow", headers=bob_hdrs).json() == {
                "following": True,
                "followersCount": 1,
            }

            # Forged CSRF rejected with 403
            assert (
                client.delete(
                    "/api/users/AliceInt/follow",
                    headers=_cookie_headers(
                        {"cw_session": bob_tok, "cw_csrf": "fake"},
                        {"X-CW-CSRF": "fake"},
                    ),
                ).status_code
                == 403
            )

            # Profile reflects real counts, perfs, follow state, online + active match
            prof = client.get(
                "/api/users/AliceInt",
                headers=_cookie_headers({"cw_session": bob_tok}),
            ).json()
            assert prof["username"] == "AliceInt"
            assert prof["online"] is True
            assert prof["currentMatchId"] == "active-m1"
            assert prof["isFollowing"] is True
            assert prof["followersCount"] == 1
            assert prof["counts"]["all"] == 1
            assert prof["counts"]["rated"] == 1
            assert prof["perfs"]["blitz"]["games"] == 1
            assert prof["perfs"]["blitz"]["provisional"] is True

            # Rating history + games + bulk PGN + search + leaderboard + following
            hist = client.get("/api/users/AliceInt/rating-history").json()
            assert len(hist["perfs"]["blitz"]) == 1
            assert hist["perfs"]["blitz"][0]["matchId"] == match["id"]

            games = client.get("/api/users/AliceInt/games?perf=blitz&rated=true").json()
            assert games["total"] == 1
            assert games["games"][0]["eco"] == "B20"

            pgn = client.get("/api/users/AliceInt/games/pgn")
            assert pgn.status_code == 200
            assert "1. e4 c5 1-0" in pgn.text

            search = client.get("/api/users/search?q=ali").json()
            assert [u["username"] for u in search["users"]] == ["AliceInt"]

            flw = client.get(
                "/api/social/following",
                headers=_cookie_headers({"cw_session": bob_tok}),
            ).json()
            assert len(flw["following"]) == 1
            assert flw["following"][0]["username"] == "AliceInt"
            assert flw["following"][0]["currentMatchId"] == "active-m1"

            lb = client.get("/api/leaderboard/blitz").json()
            assert lb["perf"] == "blitz"
            assert len(lb["players"]) == 2
            assert lb["players"][0]["rank"] == 1
            assert lb["players"][0]["rating"] > lb["players"][1]["rating"]

            # Self-follow rejected with 400
            alice_hdrs = _cookie_headers(
                {"cw_session": alice_tok, "cw_csrf": alice_csrf},
                {"X-CW-CSRF": alice_csrf},
            )
            assert client.post("/api/users/AliceInt/follow", headers=alice_hdrs).status_code == 400
        finally:
            profiles.reset_profile_services()
            acct.close()
