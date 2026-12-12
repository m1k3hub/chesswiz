"""Calabar restart safety and atomic play-state transitions."""
from __future__ import annotations

import concurrent.futures
import threading

import pytest

from db.play_state import PlayStateStore
from play_service import PlayService
from rating import RatingStore


def service_for(url: str) -> PlayService:
    store = PlayStateStore(url)
    return PlayService(store=store, ratings=RatingStore(store))


def user(name: str) -> dict:
    return {"id": name, "name": name.title(), "rating": 1500}


def seek_payload(*, rated: bool = False, variant: str = "standard", seconds: int = 180, start_fen: str | None = None) -> dict:
    return {
        "timeControl": {"kind": "blitz", "baseSeconds": seconds, "incrementSeconds": 2},
        "rated": rated,
        "variant": variant,
        "color": "w",
        "startFen": start_fen,
    }


def pair(service: PlayService, **kwargs) -> tuple[str, dict, dict]:
    a, b = user("alice"), user("bob")
    seek = service.create_seek(a, seek_payload(**kwargs))
    match = service.accept_seek(b, seek["id"])
    return match["id"], a, b


def test_active_seek_match_offer_and_clock_restore(tmp_path):
    url = f"sqlite:///{tmp_path}/play.db"
    first = service_for(url)
    pending = first.create_seek(user("charlie"), seek_payload())
    match_id, a, b = pair(first)
    first.submit_move(a, match_id, "e2e4")
    first.offer(a, match_id, "draw")
    match = first.get_match(match_id)
    match["clocks"]["whiteMs"] = 123456

    # Persist the non-default clock through the store's public commit seam.
    first.store.commit(matches={match_id: first._records[match_id]})

    restored = service_for(url)
    assert restored.list_my_seeks("charlie")[0]["id"] == pending["id"]
    assert restored.list_seeks("nobody")
    recovered = restored.get_match(match_id)
    assert recovered["ply"] == 1
    assert recovered["drawOfferSide"] == "w"
    assert recovered["clocks"]["whiteMs"] == 123456
    moves = restored.get_match_moves(match_id)
    assert [(m["san"], m["uci"]) for m in moves] == [("e4", "e2e4")]
    assert restored._records[match_id]["fen"].startswith("rnbqkbnr/pppppppp/8/8/4P3/8/")


def test_downtime_timeout_is_computed_after_restore(tmp_path):
    url = f"sqlite:///{tmp_path}/play.db"
    first = service_for(url)
    match_id, a, _ = pair(first, seconds=1)
    rec = first._records[match_id]
    rec["match"]["clockUpdatedAt"] -= 5000
    first.store.commit(matches={match_id: rec})

    restored = service_for(url)
    restored.check_timeouts()
    assert restored.get_match(match_id)["status"] == "finished"
    assert restored.get_match(match_id)["result"] == {"kind": "timeout", "winner": "b"}


def test_finished_history_ratings_rematch_and_abort_restore(tmp_path):
    url = f"sqlite:///{tmp_path}/play.db"
    first = service_for(url)
    rated_id, a, b = pair(first, rated=True)
    for mover, uci in [(a, "f2f3"), (b, "e7e5"), (a, "g2g4"), (b, "d8h4")]:
        first.submit_move(mover, rated_id, uci)
    before_a = first.ratings.get("alice")
    before_b = first.ratings.get("bob")
    first.offer(a, rated_id, "rematch")
    first.respond_offer(b, rated_id, True)
    rematch_id = next(mid for mid, rec in first._records.items() if rec["match"]["status"] == "playing")
    aborted_id, a2, _ = pair(first)
    first.abort(a2, aborted_id)
    aborted_ratings = first.ratings.get("alice")

    restored = service_for(url)
    assert restored.ratings.get("alice") == before_a == aborted_ratings
    assert restored.ratings.get("bob") == before_b
    assert restored.get_match(rated_id)["result"]["kind"] == "mate"
    assert restored.get_match(rematch_id)["status"] == "playing"
    assert restored.get_match(rematch_id)["id"] != rated_id
    assert restored.get_match(aborted_id)["result"]["kind"] == "aborted"
    assert len(restored.list_my_games("alice")) == 2


def test_commit_precedes_event_and_failure_rolls_back(tmp_path):
    url = f"sqlite:///{tmp_path}/play.db"
    store = PlayStateStore(url)
    calls: list[str] = []
    original_commit = store.commit
    def recording_commit(**kwargs):
        calls.append("commit")
        return original_commit(**kwargs)
    store.commit = recording_commit
    service = PlayService(store=store, ratings=RatingStore(store))
    service.subscribe(lambda event: calls.append(event["type"]))
    service.create_seek(user("alice"), seek_payload())
    assert calls == ["commit", "seek.created"]

    class FailingStore(PlayStateStore):
        def commit(self, **kwargs):
            raise RuntimeError("injected commit failure")

    failing = FailingStore(url)
    service = PlayService(store=failing, ratings=RatingStore(failing))
    events: list[str] = []
    service.subscribe(lambda event: events.append(event["type"]))
    with pytest.raises(RuntimeError, match="injected"):
        service.create_seek(user("alice"), seek_payload())
    assert events == []
    # The earlier seek committed before the injected failure remains intact;
    # the failed seek was not added on top of it.
    assert len(service.list_seeks("nobody")) == 1
    assert len(service_for(url).list_seeks("nobody")) == 1


def test_only_one_racing_move_commits(tmp_path):
    url = f"sqlite:///{tmp_path}/play.db"
    service = service_for(url)
    match_id, a, _ = pair(service)
    barrier = threading.Barrier(2)
    outcomes: list[str] = []
    def move():
        barrier.wait()
        try:
            service.submit_move(a, match_id, "e2e4")
            outcomes.append("ok")
        except Exception:
            outcomes.append("rejected")
    with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
        list(pool.map(lambda _: move(), range(2)))
    assert outcomes.count("ok") == 1
    assert outcomes.count("rejected") == 1
    assert service.get_match(match_id)["ply"] == 1
    assert len(service_for(url).get_match_moves(match_id)) == 1


def test_terminal_recovery_does_not_reapply_rating(tmp_path):
    url = f"sqlite:///{tmp_path}/play.db"
    first = service_for(url)
    match_id, a, b = pair(first, rated=True)
    first.resign(a, match_id)
    before = first.ratings.get("alice")
    restored = service_for(url)
    restored.check_timeouts()
    restored.check_timeouts()
    assert restored.ratings.get("alice") == before
    with pytest.raises(ValueError, match="finished"):
        restored.resign(a, match_id)
    assert restored.ratings.get("alice") == before
