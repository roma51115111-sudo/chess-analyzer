"""Одни и те же проверки для MemoryStore и MySQLStore. MySQL-вариант пропускается без TEST_DB_*."""
from datetime import datetime, timedelta

import pytest

from auth.store import (Challenge, ItemIn, LinkConflict, LinkLocked, ProviderAlreadyLinked, QuotaExceeded, SyncLimits,
                        UserGone)
from auth.tokens import hash_refresh
from conftest import add_unverified_user, run_threads

KINDS = ["memory", "mysql"]
NOW = datetime(2027, 1, 15, 8, 0, 0)
LIM = SyncLimits(1000, 20 * 1024 * 1024)


def it(key, payload='{"a":1}', cua=None):
    return ItemIn(key, payload, cua)


def new_user(store, sub="g1", email="u@example.com"):
    return store.login_google(sub, email, NOW)


def start_chain(store, user, tag="t1", family="fam-1", expires=None):
    h = hash_refresh(tag)
    store.create_refresh(user.id, family, h, expires or NOW + timedelta(days=60), NOW)
    return h


@pytest.mark.parametrize("kind", KINDS)
def test_login_creates_finds_and_links(store_factory, kind):
    st = store_factory(kind)
    u = new_user(st)
    assert u.email == "u@example.com" and u.email_verified_at is not None and u.sync_rev == 0
    assert new_user(st).id == u.id  # повторный вход
    linked = st.login_google("g-other", "u@example.com", NOW)  # другая связка, та же подтверждённая почта
    assert linked.id == u.id
    assert st.providers(u.id) == ["google"]
    assert sorted(st.identity_subs(u.id, "google")) == ["g-other", "g1"]
    assert st.get_user("00000000-0000-4000-8000-000000000000") is None


@pytest.mark.parametrize("kind", KINDS)
def test_unverified_user_is_deleted_and_recreated(store_factory, kind):
    st = store_factory(kind)
    old = add_unverified_user(st, "victim@example.com", NOW)
    u = st.login_google("g-real", "victim@example.com", NOW)
    assert u.id != old and st.get_user(old) is None and u.email_verified_at is not None


@pytest.mark.parametrize("kind", KINDS)
def test_parallel_first_logins_make_one_user(store_factory, kind):
    st = store_factory(kind)
    res = run_threads(6, lambda i: st.login_google("g-race", "race@example.com", NOW))
    assert all(not isinstance(r, BaseException) for r in res), res
    assert len({r.id for r in res}) == 1


@pytest.mark.parametrize("kind", KINDS)
def test_refresh_rotation_reuse_and_expiry(store_factory, kind):
    st = store_factory(kind)
    u = new_user(st)
    h0 = start_chain(st, u, "t0")
    exp = NOW + timedelta(days=60)
    r1 = st.rotate_refresh(h0, hash_refresh("t1"), exp, NOW)
    assert (r1.status, r1.user_id, r1.family_id) == ("ok", u.id, "fam-1")
    assert st.rotate_refresh(hash_refresh("unknown"), hash_refresh("x"), exp, NOW).status == "invalid"
    r2 = st.rotate_refresh(hash_refresh("t1"), hash_refresh("t2"), exp, NOW)
    assert r2.status == "ok"
    assert st.rotate_refresh(h0, hash_refresh("t3"), exp, NOW).status == "reuse"  # старый токен
    assert st.rotate_refresh(hash_refresh("t2"), hash_refresh("t4"), exp, NOW).status == "reuse"  # цепочка мертва
    h = start_chain(st, u, "short", "fam-2", expires=NOW + timedelta(seconds=10))
    assert st.rotate_refresh(h, hash_refresh("n"), exp, NOW + timedelta(seconds=11)).status == "invalid"


@pytest.mark.parametrize("kind", KINDS)
def test_parallel_rotation_has_single_winner(store_factory, kind):
    st = store_factory(kind)
    u = new_user(st)
    h0 = start_chain(st, u, "race")
    exp = NOW + timedelta(days=60)
    res = run_threads(8, lambda i: st.rotate_refresh(h0, hash_refresh(f"new-{i}"), exp, NOW))
    assert all(not isinstance(r, BaseException) for r in res), res
    assert sorted(r.status for r in res) == ["ok"] + ["reuse"] * 7


@pytest.mark.parametrize("kind", KINDS)
def test_revoke_family_and_create_for_missing_user(store_factory, kind):
    st = store_factory(kind)
    u = new_user(st)
    h = start_chain(st, u, "a")
    st.rotate_refresh(h, hash_refresh("b"), NOW + timedelta(days=1), NOW)
    st.revoke_family_by_hash(hash_refresh("b"), NOW)
    assert st.rotate_refresh(hash_refresh("b"), hash_refresh("c"), NOW + timedelta(days=1), NOW).status == "reuse"
    st.revoke_family_by_hash(hash_refresh("never-existed"), NOW)  # не падает
    with pytest.raises(UserGone):
        st.create_refresh("00000000-0000-4000-8000-000000000000", "f", hash_refresh("z"), NOW + timedelta(days=1), NOW)


@pytest.mark.parametrize("kind", KINDS)
def test_cleanup_removes_expired_revoked_and_unverified(store_factory, kind):
    st = store_factory(kind)
    u = new_user(st)
    start_chain(st, u, "expired", "f-exp", expires=NOW - timedelta(seconds=1))
    live = start_chain(st, u, "live", "f-live")
    gone = start_chain(st, u, "revoked", "f-rev")
    st.revoke_family_by_hash(gone, NOW - timedelta(days=8))
    fresh_rev = start_chain(st, u, "revoked-recent", "f-rev2")
    st.revoke_family_by_hash(fresh_rev, NOW - timedelta(days=1))
    old_unv = add_unverified_user(st, "old@example.com", NOW - timedelta(hours=25))
    new_unv = add_unverified_user(st, "new@example.com", NOW - timedelta(hours=1))
    out = st.cleanup(NOW, 7)
    assert out == {"refresh_tokens": 2, "users": 1}
    assert st.get_user(old_unv) is None and st.get_user(new_unv) is not None and st.get_user(u.id) is not None
    assert st.rotate_refresh(live, hash_refresh("n"), NOW + timedelta(days=1), NOW).status == "ok"
    assert st.rotate_refresh(fresh_rev, hash_refresh("m"), NOW + timedelta(days=1), NOW).status == "reuse"
    assert st.rotate_refresh(gone, hash_refresh("o"), NOW + timedelta(days=1), NOW).status == "invalid"


@pytest.mark.parametrize("kind", KINDS)
def test_items_put_list_and_rev(store_factory, kind):
    st = store_factory(kind)
    u = new_user(st)
    r = st.put_items(u.id, "analysis", [it("a"), it("b", '{"b":2}')], NOW, LIM)
    assert (r.accepted, r.skipped, r.rev) == (2, 0, 2)
    r = st.put_items(u.id, "analysis", [it("a", '{"a":9}')], NOW, LIM)
    assert (r.accepted, r.rev) == (1, 3)
    rows, more = st.list_items(u.id, "analysis", 0, 10)
    assert [(x.key, x.rev, x.payload) for x in rows] == [("b", 2, '{"b":2}'), ("a", 3, '{"a":9}')] and not more
    rows, more = st.list_items(u.id, "analysis", 0, 1)
    assert len(rows) == 1 and more
    assert st.list_items(u.id, "other", 0, 10) == ([], False)
    assert st.get_user(u.id).sync_rev == 3
    assert st.status(u.id) == (2, len('{"b":2}') + len('{"a":9}'))


@pytest.mark.parametrize("kind", KINDS)
def test_items_client_updated_at_rule(store_factory, kind):
    st = store_factory(kind)
    u = new_user(st)
    t = datetime(2027, 1, 1, 10, 0, 0, 500000)
    st.put_items(u.id, "analysis", [it("a", '{"v":1}', t)], NOW, LIM)
    r = st.put_items(u.id, "analysis", [it("a", '{"v":0}', t - timedelta(milliseconds=1))], NOW, LIM)
    assert (r.accepted, r.skipped) == (0, 1)  # точность до миллисекунды сохраняется
    assert st.put_items(u.id, "analysis", [it("a", '{"v":2}', t)], NOW, LIM).accepted == 1
    assert st.put_items(u.id, "analysis", [it("a", '{"v":3}', None)], NOW, LIM).accepted == 1


@pytest.mark.parametrize("kind", KINDS)
def test_items_isolated_per_user_and_cascade(store_factory, kind):
    st = store_factory(kind)
    a, b = new_user(st, "ga", "a@example.com"), new_user(st, "gb", "b@example.com")
    st.put_items(a.id, "analysis", [it("k", '{"o":"a"}')], NOW, LIM)
    st.put_items(b.id, "analysis", [it("k", '{"o":"b"}')], NOW, LIM)
    assert st.list_items(a.id, "analysis", 0, 10)[0][0].payload == '{"o":"a"}'
    start_chain(st, a)
    assert st.delete_user(a.id) is True and st.delete_user(a.id) is False
    assert st.status(a.id) == (0, 0) and st.list_items(a.id, "analysis", 0, 10) == ([], False)
    assert st.identity_subs(a.id, "google") == [] and st.get_user(a.id) is None
    assert st.status(b.id)[0] == 1  # чужие данные не тронуты


@pytest.mark.parametrize("kind", KINDS)
def test_put_for_missing_user(store_factory, kind):
    st = store_factory(kind)
    with pytest.raises(UserGone):
        st.put_items("00000000-0000-4000-8000-000000000000", "analysis", [it("a")], NOW, LIM)


@pytest.mark.parametrize("kind", KINDS)
def test_quota_is_atomic(store_factory, kind):
    st = store_factory(kind)
    u = new_user(st)
    lim = SyncLimits(3, 10_000)
    st.put_items(u.id, "analysis", [it("a"), it("b")], NOW, lim)
    with pytest.raises(QuotaExceeded) as ei:
        st.put_items(u.id, "analysis", [it("c"), it("d")], NOW, lim)
    assert ei.value.reason == "items"
    assert st.status(u.id)[0] == 2 and st.get_user(u.id).sync_rev == 2  # откат: ни записей, ни rev
    with pytest.raises(QuotaExceeded) as ei:
        st.put_items(u.id, "analysis", [it("c", '{"x":"' + "a" * 200 + '"}')], NOW, SyncLimits(3, 100))
    assert ei.value.reason == "bytes"


@pytest.mark.parametrize("kind", KINDS)
def test_parallel_puts_give_unique_gapless_revs(store_factory, kind):
    st = store_factory(kind)
    u = new_user(st)
    res = run_threads(8, lambda i: st.put_items(u.id, "analysis", [it(f"k{i}-{j}") for j in range(5)], NOW, LIM))
    assert all(not isinstance(r, BaseException) for r in res), res
    rows, _ = st.list_items(u.id, "analysis", 0, 200)
    assert sorted(r.rev for r in rows) == list(range(1, 41))  # 40 записей, rev 1..40 без дублей и пропусков
    assert st.get_user(u.id).sync_rev == 40
    assert sorted(r.rev for r in res) == sorted(r.rev for r in res) and max(r.rev for r in res) == 40


# ---------- привязка шахматных аккаунтов ----------
MONTH = timedelta(days=30)


def two_users(st):
    return new_user(st, "ga", "a@example.com"), new_user(st, "gb", "b@example.com")


def link(st, user, uid="42", provider="chesscom", name="magnus", now=NOW, code=None):
    return st.link_account(user.id, provider, uid, name, now, MONTH, code)


def unlink(st, user, provider="chesscom", now=NOW):
    return st.unlink_account(user.id, provider, now, MONTH)


@pytest.mark.parametrize("kind", KINDS)
def test_link_rules_and_idempotency(store_factory, kind):
    st = store_factory(kind)
    a, b = two_users(st)
    first = link(st, a)
    again = link(st, a, name="renamed", now=NOW + timedelta(days=1))
    assert again.verified_at == first.verified_at and again.username == "renamed"
    with pytest.raises(ProviderAlreadyLinked):
        link(st, a, uid="43")
    with pytest.raises(LinkConflict):
        link(st, b)
    link(st, a, uid="magnus", provider="lichess")
    assert [(x.provider, x.provider_uid) for x in st.list_links(a.id)] == [("chesscom", "42"), ("lichess", "magnus")]
    assert st.list_links(b.id) == []
    link(st, b, uid="Ab", provider="lichess")  # не конфликтует с другими uid


@pytest.mark.parametrize("kind", KINDS)
def test_challenge_replaced_and_consumed_only_on_success(store_factory, kind):
    st = store_factory(kind)
    a, b = two_users(st)
    exp = NOW + timedelta(minutes=30)
    st.put_challenge(a.id, Challenge("chesscom", "one", "dk-AAAAAA", exp))
    st.put_challenge(a.id, Challenge("chesscom", "two", "dk-BBBBBB", exp))
    assert st.get_challenge(a.id, "chesscom") == Challenge("chesscom", "two", "dk-BBBBBB", exp)
    assert st.get_challenge(b.id, "chesscom") is None
    link(st, b)
    with pytest.raises(LinkConflict):
        link(st, a, code="dk-BBBBBB")
    assert st.get_challenge(a.id, "chesscom") is not None  # откат
    link(st, a, uid="43", code="dk-BBBBBB")
    assert st.get_challenge(a.id, "chesscom") is None


@pytest.mark.parametrize("kind", KINDS)
def test_quarantine_and_return_by_previous_owner(store_factory, kind):
    st = store_factory(kind)
    a, b = two_users(st)
    link(st, a)
    assert unlink(st, a) is True and unlink(st, a) is False
    with pytest.raises(LinkLocked) as ei:
        link(st, b, now=NOW + timedelta(days=10))
    assert ei.value.retry_after == 20 * 86400
    assert st.list_links(b.id) == []  # вставка откатилась
    link(st, a, now=NOW + timedelta(days=1))  # прежний владелец возвращает сразу
    with pytest.raises(LinkConflict):
        link(st, b)


@pytest.mark.parametrize("kind", KINDS)
def test_quarantine_expires(store_factory, kind):
    st = store_factory(kind)
    a, b = two_users(st)
    link(st, a)
    unlink(st, a)
    link(st, b, now=NOW + MONTH)
    assert st.list_links(b.id)[0].provider_uid == "42"


@pytest.mark.parametrize("kind", KINDS)
def test_unlink_cooldown_is_per_user_and_provider(store_factory, kind):
    st = store_factory(kind)
    a, _ = two_users(st)
    link(st, a)
    link(st, a, uid="nick", provider="lichess")
    unlink(st, a)
    assert unlink(st, a, "lichess") is True  # другая платформа
    link(st, a, uid="43")  # другой аккаунт той же платформы
    with pytest.raises(LinkLocked) as ei:
        unlink(st, a, now=NOW + timedelta(days=29))
    assert ei.value.retry_after == 86400 and st.list_links(a.id)
    assert unlink(st, a, now=NOW + MONTH) is True


@pytest.mark.parametrize("kind", KINDS)
def test_links_cascade_on_delete_but_quarantine_stays(store_factory, kind):
    st = store_factory(kind)
    a, b = two_users(st)
    link(st, a)
    unlink(st, a)
    link(st, a, uid="nick", provider="lichess")
    st.put_challenge(a.id, Challenge("chesscom", "x", "dk-AAAAAA", NOW))
    st.delete_user(a.id)
    assert st.list_links(a.id) == [] and st.get_challenge(a.id, "chesscom") is None
    link(st, b, uid="nick", provider="lichess")  # удаление освобождает привязанное
    with pytest.raises(LinkLocked):
        link(st, b)  # а отвязанное остаётся в карантине
    for call in (lambda: link(st, a), lambda: unlink(st, a),
                 lambda: st.put_challenge(a.id, Challenge("chesscom", "x", "dk-AAAAAA", NOW))):
        with pytest.raises(UserGone):
            call()


@pytest.mark.parametrize("kind", KINDS)
def test_parallel_users_one_account_single_winner(store_factory, kind):
    st = store_factory(kind)
    users = [new_user(st, f"g{i}", f"u{i}@example.com") for i in range(8)]
    for n in range(10):
        res = run_threads(8, lambda i: link(st, users[i], uid=f"acc-{n}", provider=f"p{n}"))
        lost = [r for r in res if isinstance(r, BaseException)]
        assert len(lost) == 7 and all(isinstance(r, LinkConflict) for r in lost), res


@pytest.mark.parametrize("kind", KINDS)
def test_parallel_two_accounts_one_user_single_winner(store_factory, kind):
    st = store_factory(kind)
    a, _ = two_users(st)
    for n in range(10):
        res = run_threads(4, lambda i: link(st, a, uid=f"acc-{n}-{i}", provider=f"p{n}"))
        lost = [r for r in res if isinstance(r, BaseException)]
        assert len(lost) == 3 and all(isinstance(r, ProviderAlreadyLinked) for r in lost), res


@pytest.mark.parametrize("kind", KINDS)
def test_unlink_racing_with_foreign_link_never_bypasses_quarantine(store_factory, kind):
    st = store_factory(kind)
    a, b = two_users(st)
    for n in range(60):
        p = f"p{n}"
        link(st, a, uid=f"acc-{n}", provider=p)
        res = run_threads(2, lambda i: unlink(st, a, p) if i == 0 else link(st, b, uid=f"acc-{n}", provider=p))
        assert res[0] is True and isinstance(res[1], (LinkConflict, LinkLocked)), res
