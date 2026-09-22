"""
Referral system tests.

Run:  python3 test_referrals.py          (from backend/)

Two things are faked, and nothing else:

  * **MongoDB** — mongomock, so the suite never touches the real Atlas cluster.
  * **RevenueCat** — `server.rc_request` is replaced by `FakeRevenueCat`, which
    models the parts of the v1 API this feature uses: reading a customer's
    entitlement expiry, and granting a promotional entitlement until an absolute
    instant. It models them faithfully enough to *fail* if the reward logic ever
    double-extends, which is the single most important thing these tests check.

The real Flask routes, the real referral logic and the real idempotency guards
all run unmodified.

Safety: every environment variable that could point at production is overridden
*before* `server` is imported. `load_dotenv()` does not override variables that
are already set, so this is what keeps the suite off the real database, off
Telegram and off RevenueCat. The guard assertions below fail loudly if that ever
stops being true.
"""

from __future__ import annotations

import os
import sys
import traceback
from datetime import datetime, timedelta, timezone

# ── Isolation: set before importing server, so load_dotenv() can't win ──────
os.environ["MONGODB_URI"] = "mongodb://127.0.0.1:27099/?serverSelectionTimeoutMS=50"
os.environ["MONGODB_DB"] = "light_test"
os.environ["TELEGRAM_BOT_TOKEN"] = ""
os.environ["TELEGRAM_CHAT_ID"] = ""
os.environ["GEMINI_API_KEY"] = ""
os.environ["OPENAI_API_KEY"] = ""
os.environ["GEOIP_LOOKUP_URL"] = ""
os.environ["REVENUECAT_SECRET_KEY"] = "sk_fake_for_tests"
os.environ["REVENUECAT_WEBHOOK_AUTH"] = "test-webhook-secret"
os.environ["REVENUECAT_ENTITLEMENT_ID"] = "Weight Loss App Pro"
os.environ["JWT_SECRET"] = "test-secret"

import mongomock  # noqa: E402
import server  # noqa: E402

assert "127.0.0.1:27099" in server.MONGODB_URI, "refusing to run against a real database"
assert not server.TELEGRAM_BOT_TOKEN, "refusing to run with Telegram configured"

ENTITLEMENT = "Weight Loss App Pro"
WEBHOOK_AUTH = "test-webhook-secret"


# ── Fake RevenueCat ────────────────────────────────────────────────────────

class FakeRevenueCat:
    """A small but honest model of the RevenueCat v1 endpoints we call.

    Entitlement expiry is `max(store subscription expiry, promotional expiry)`,
    which mirrors how RevenueCat resolves multiple sources — and is precisely why
    a double-extension bug shows up here as a 14-day expiry instead of 7.
    """

    def __init__(self):
        self.subscribers: dict[str, dict] = {}
        self.calls: list[tuple[str, str, dict | None]] = []
        self.fail_grants_for: set[str] = set()      # app_user_id -> raise on grant
        self.fail_extends_for: set[str] = set()     # app_user_id -> raise on /extend
        self.fail_next_get = False
        self.reject_absolute = False                # simulate end_time_ms unsupported

    # -- test helpers -----------------------------------------------------
    def set_store_subscription(self, app_user_id: str, expires: datetime | None,
                               lifetime: bool = False, period_type: str = "normal",
                               store: str = "app_store", transaction_id: str = "txn-1",
                               billing_issues: datetime | None = None,
                               grace_period_expires: datetime | None = None):
        self.subscribers[app_user_id] = {
            "store_expires": expires,
            "promo_expires": None,
            "lifetime": lifetime,
            "period_type": period_type,
            "store": store,
            "transaction_id": transaction_id,
            "billing_issues": billing_issues,
            "grace_period_expires": grace_period_expires,
        }

    def extend_calls(self, app_user_id: str) -> list[int]:
        """Days requested per /extend call — the sequence a double-extension bug
        would show up in."""
        return [b["extend_by_days"] for m, p, b in self.calls
                if m == "POST" and p.endswith("/extend")
                and f"/subscribers/{app_user_id}/" in p]

    def store_expiry(self, app_user_id: str) -> datetime | None:
        sub = self.subscribers.get(app_user_id)
        return sub["store_expires"] if sub else None

    def entitlement_expiry(self, app_user_id: str) -> datetime | None:
        sub = self.subscribers.get(app_user_id)
        if not sub or sub["lifetime"]:
            return None
        dates = [d for d in (sub["store_expires"], sub["promo_expires"]) if d]
        return max(dates) if dates else None

    def grant_count(self, app_user_id: str) -> int:
        return sum(1 for method, path, _ in self.calls
                   if method == "POST" and f"/subscribers/{app_user_id}/" in path)

    # -- the seam ---------------------------------------------------------
    def request(self, method: str, path: str, body: dict | None = None, timeout: int = 15) -> dict:
        self.calls.append((method, path, body))

        import urllib.parse
        parts = [urllib.parse.unquote(p) for p in path.strip("/").split("/")]
        # ['subscribers', '<id>'] or ['subscribers','<id>','entitlements','<e>','promotional']
        app_user_id = parts[1]

        if method == "GET":
            if self.fail_next_get:
                self.fail_next_get = False
                raise server.RevenueCatError("simulated network failure on GET")
            if app_user_id not in self.subscribers:
                raise server.RevenueCatError(f"HTTP 404 from GET {path}: not found")
            return {"subscriber": self._subscriber_json(app_user_id)}

        if method == "POST" and parts[-1] == "extend":
            if app_user_id in self.fail_extends_for:
                raise server.RevenueCatError("HTTP 400 from POST: simulated extend rejection")
            sub = self.subscribers.get(app_user_id)
            if sub is None or not sub["store_expires"]:
                raise server.RevenueCatError("HTTP 404 from POST: no subscription")
            days = (body or {}).get("extend_by_days")
            assert isinstance(days, int) and 1 <= days <= 90, f"bad extend_by_days: {days}"
            assert (body or {}).get("extend_reason_code") in (0, 1, 2, 3)
            # This is the point of the model: extension moves the *store* expiry,
            # i.e. the real billing date — not a parallel promo grant.
            sub["store_expires"] = sub["store_expires"] + timedelta(days=days)
            return {"subscriber": self._subscriber_json(app_user_id)}

        if method == "POST" and parts[-1] == "promotional":
            if app_user_id in self.fail_grants_for:
                raise server.RevenueCatError("HTTP 500 from POST: simulated grant failure")
            if "end_time_ms" in (body or {}):
                if self.reject_absolute:
                    raise server.RevenueCatError("HTTP 400 from POST: end_time_ms unsupported")
                target = datetime.fromtimestamp(body["end_time_ms"] / 1000, tz=timezone.utc)
            else:
                target = server.utcnow() + timedelta(days=7)
            sub = self.subscribers.setdefault(
                app_user_id, {"store_expires": None, "promo_expires": None, "lifetime": False})
            sub["promo_expires"] = target
            return {"subscriber": self._subscriber_json(app_user_id)}

        raise server.RevenueCatError(f"unexpected call {method} {path}")

    def _subscriber_json(self, app_user_id: str) -> dict:
        sub = self.subscribers[app_user_id]

        def iso(d):
            return d.isoformat().replace("+00:00", "Z") if d else None

        if sub["lifetime"]:
            entitlements = {ENTITLEMENT: {"expires_date": None, "product_identifier": "lifetime"}}
        else:
            expiry = self.entitlement_expiry(app_user_id)
            entitlements = ({ENTITLEMENT: {"expires_date": iso(expiry),
                                           "product_identifier": "sub"}}
                            if expiry else {})
        subscriptions = {}
        if sub["store_expires"] or sub["lifetime"]:
            subscriptions["sub"] = {
                "expires_date": iso(sub["store_expires"]),
                "period_type": sub.get("period_type", "normal"),
                "store": sub.get("store", "app_store"),
                "store_transaction_id": sub.get("transaction_id"),
                "billing_issues_detected_at": iso(sub.get("billing_issues")),
                "grace_period_expires_date": iso(sub.get("grace_period_expires")),
            }
        return {"original_app_user_id": app_user_id,
                "entitlements": entitlements,
                "subscriptions": subscriptions}


# ── Harness ────────────────────────────────────────────────────────────────

rc = FakeRevenueCat()


def reset_world():
    """Fresh in-memory database + RevenueCat for every test."""
    global rc
    mock_client = mongomock.MongoClient()
    mock_db = mock_client["light_test"]

    server.client = mock_client
    server.db = mock_db
    server.users = mock_db.users
    server.weight_logs = mock_db.weight_logs
    server.chat_messages = mock_db.chat_messages
    server.feedback = mock_db.feedback
    server.referrals = mock_db.referrals
    server.revenuecat_events = mock_db.revenuecat_events
    server.ensure_indexes()

    rc = FakeRevenueCat()
    server.rc_request = rc.request

    server.REFERRAL_QUALIFY_ON_TRIAL = True
    server.REFERRAL_USE_SUBSCRIPTION_EXTENSION = True
    server.REFERRAL_REWARD_REFERRED_USER = False   # referred user's benefit is the discounted paywall
    server.REFERRAL_MAX_EXTENSIONS_PER_YEAR = 2
    server.REFERRAL_ALLOW_SANDBOX = True
    server.app.config["TESTING"] = True
    return server.app.test_client()


def make_user(client, email: str, name: str = "Test User") -> tuple[str, str]:
    """Sign up through the real route. Returns (user_id, bearer token)."""
    resp = client.post("/auth/signup", json={
        "email": email, "password": "pw",
        "onboarding": {"name": name, "start_weight_kg": 90.0, "goal_weight_kg": 80.0},
    })
    assert resp.status_code == 201, resp.get_json()
    body = resp.get_json()
    return body["user"]["id"], body["token"]


def auth(token: str) -> dict:
    return {"Authorization": f"Bearer {token}"}


def purchase_event(app_user_id: str, event_id: str = "evt-1", kind: str = "INITIAL_PURCHASE",
                   period: str = "NORMAL", environment: str = "PRODUCTION",
                   aliases: list[str] | None = None) -> dict:
    return {"event": {
        "id": event_id, "type": kind, "app_user_id": app_user_id,
        "original_app_user_id": app_user_id, "aliases": aliases or [app_user_id],
        "period_type": period, "environment": environment,
        "product_id": "light_monthly", "entitlement_ids": [ENTITLEMENT],
        "transaction_id": "txn-webhook-1", "original_transaction_id": "txn-webhook-1",
    }}


def send_webhook(client, event: dict, token: str = WEBHOOK_AUTH):
    return client.post("/webhooks/revenuecat", json=event,
                       headers={"Authorization": token})


def days_between(a: datetime, b: datetime) -> float:
    return (a - b).total_seconds() / 86400


# ── Tests ──────────────────────────────────────────────────────────────────

def test_signup_allocates_a_usable_code():
    client = reset_world()
    _, token = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token)).get_json()["referral_code"]

    assert len(code) == 6, code
    assert all(c in server.REFERRAL_CODE_ALPHABET for c in code), code
    assert not (set("01ILO") & set(code)), f"ambiguous character in {code}"


def test_code_is_stable_and_permanent():
    client = reset_world()
    _, token = make_user(client, "a@example.com")
    first = client.get("/referrals/me", headers=auth(token)).get_json()["referral_code"]
    second = client.get("/referrals/me", headers=auth(token)).get_json()["referral_code"]
    assert first == second


def test_legacy_account_gets_a_code_lazily():
    """Backward compatibility: accounts created before referrals shipped have no
    code field at all and must get one without any migration."""
    client = reset_world()
    user_id, token = make_user(client, "old@example.com")
    server.users.update_one({"_id": server.ObjectId(user_id)},
                            {"$unset": {"referral_code": ""}})
    assert server.users.find_one({"_id": server.ObjectId(user_id)}).get("referral_code") is None

    code = client.get("/referrals/me", headers=auth(token)).get_json()["referral_code"]
    assert code and len(code) == 6


def test_apply_creates_pending_referral():
    client = reset_world()
    _, token_a = make_user(client, "a@example.com", "Alice")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    _, token_b = make_user(client, "b@example.com", "Bob")

    resp = client.post("/referrals/apply", json={"code": code}, headers=auth(token_b))
    assert resp.status_code == 201, resp.get_json()
    assert resp.get_json()["referral"]["status"] == "PENDING"
    assert server.referrals.count_documents({}) == 1
    # Crucially: no reward yet, just because a code was entered.
    referral = server.referrals.find_one({})
    assert referral["referrer_reward_granted_at"] is None
    assert referral["referred_reward_granted_at"] is None


def test_code_entry_is_case_and_space_insensitive():
    client = reset_world()
    _, token_a = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    _, token_b = make_user(client, "b@example.com")

    resp = client.post("/referrals/apply", json={"code": f"  {code.lower()} "},
                       headers=auth(token_b))
    assert resp.status_code == 201, resp.get_json()


def test_invalid_code_rejected_and_creates_nothing():
    client = reset_world()
    _, token_b = make_user(client, "b@example.com")
    resp = client.post("/referrals/apply", json={"code": "WRONG9"}, headers=auth(token_b))
    assert resp.status_code == 404
    assert resp.get_json()["reason"] == "invalid"
    assert server.referrals.count_documents({}) == 0


def test_self_referral_rejected():
    client = reset_world()
    _, token_a = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    resp = client.post("/referrals/apply", json={"code": code}, headers=auth(token_a))
    assert resp.status_code == 400
    assert resp.get_json()["reason"] == "self"
    assert server.referrals.count_documents({}) == 0


def test_second_code_rejected_and_first_is_permanent():
    client = reset_world()
    _, token_a = make_user(client, "a@example.com")
    _, token_c = make_user(client, "c@example.com")
    code_a = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    code_c = client.get("/referrals/me", headers=auth(token_c)).get_json()["referral_code"]
    _, token_b = make_user(client, "b@example.com")

    assert client.post("/referrals/apply", json={"code": code_a},
                       headers=auth(token_b)).status_code == 201
    resp = client.post("/referrals/apply", json={"code": code_c}, headers=auth(token_b))
    assert resp.status_code == 409
    assert resp.get_json()["reason"] == "already_used"
    assert server.referrals.find_one({})["referral_code"] == code_a


def test_validate_endpoint_leaks_nothing():
    client = reset_world()
    _, token_a = make_user(client, "a@example.com", "Alice")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]

    good = client.post("/referrals/validate", json={"code": code}).get_json()
    bad = client.post("/referrals/validate", json={"code": "ZZZZZZ"}).get_json()
    assert good == {"valid": True}
    assert bad == {"valid": False}


def _setup_qualified_pair(client, referrer_expiry, referred_expiry):
    """A→B referral applied, with both users' current entitlement state set."""
    user_a, token_a = make_user(client, "a@example.com", "Alice")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    user_b, token_b = make_user(client, "b@example.com", "Bob")
    rc.set_store_subscription(user_a, referrer_expiry)
    client.post("/referrals/apply", json={"code": code}, headers=auth(token_b))
    rc.set_store_subscription(user_b, referred_expiry)
    return user_a, token_a, user_b, token_b


def test_full_flow_rewards_the_referrer():
    client = reset_world()
    now = server.utcnow()
    a_expiry = now + timedelta(days=16)     # referrer, mid-subscription
    b_expiry = now + timedelta(days=30)     # referred, just purchased monthly
    user_a, token_a, user_b, token_b = _setup_qualified_pair(client, a_expiry, b_expiry)

    resp = send_webhook(client, purchase_event(user_b))
    assert resp.status_code == 200, resp.get_json()
    assert resp.get_json()["status"] == "rewarded"

    assert abs(days_between(rc.entitlement_expiry(user_a), a_expiry) - 7) < 0.01
    # The referred user gets no days — their benefit was the discounted paywall.
    assert rc.entitlement_expiry(user_b) == b_expiry
    assert rc.extend_calls(user_b) == []

    referral = server.referrals.find_one({})
    assert referral["status"] == "REWARDED"
    assert referral["referrer_reward_granted_at"] is not None
    assert referral["referred_reward_granted_at"] is not None      # settled, not granted
    assert referral["referred_reward_mode"] == "discounted_paywall"
    assert referral["qualified_at"] is not None


def test_duplicate_webhook_delivery_grants_once():
    """The headline idempotency case: the same event delivered five times."""
    client = reset_world()
    now = server.utcnow()
    a_expiry, b_expiry = now + timedelta(days=16), now + timedelta(days=30)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, b_expiry)

    for _ in range(5):
        resp = send_webhook(client, purchase_event(user_b, event_id="evt-dup"))
        assert resp.status_code == 200

    assert abs(days_between(rc.entitlement_expiry(user_a), a_expiry) - 7) < 0.01, "referrer double-extended"
    assert rc.entitlement_expiry(user_b) == b_expiry, "referred user should get no days"
    assert server.revenuecat_events.count_documents({}) == 1


def test_distinct_events_for_same_user_grant_once():
    """Different event ids (e.g. INITIAL_PURCHASE then a resend with a new id)
    must still not stack — event-level dedup can't be the only defence."""
    client = reset_world()
    now = server.utcnow()
    a_expiry, b_expiry = now + timedelta(days=16), now + timedelta(days=30)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, b_expiry)

    send_webhook(client, purchase_event(user_b, event_id="evt-1"))
    send_webhook(client, purchase_event(user_b, event_id="evt-2"))

    assert abs(days_between(rc.entitlement_expiry(user_a), a_expiry) - 7) < 0.01
    assert rc.entitlement_expiry(user_b) == b_expiry


def test_partial_failure_then_retry_grants_only_missing_side():
    """Case B: referred succeeds, referrer fails, retry must not re-grant referred.

    Runs with the two-sided policy on, because that is the only configuration
    where two sides can fail independently — the retry machinery it verifies is
    shared by both policies.
    """
    client = reset_world()
    server.REFERRAL_REWARD_REFERRED_USER = True
    now = server.utcnow()
    a_expiry, b_expiry = now + timedelta(days=16), now + timedelta(days=30)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, b_expiry)

    rc.fail_grants_for.add(user_a)
    rc.fail_extends_for.add(user_a)      # block both mechanisms, not just promo
    resp = send_webhook(client, purchase_event(user_b, event_id="evt-partial"))
    assert resp.status_code == 500, "a half-failed reward must ask RevenueCat to retry"

    referral = server.referrals.find_one({})
    assert referral["status"] == "QUALIFIED", "must not be REWARDED with a side outstanding"
    assert referral["referred_reward_granted_at"] is not None
    assert referral["referrer_reward_granted_at"] is None
    assert referral["referrer_reward_error"]
    assert abs(days_between(rc.entitlement_expiry(user_b), b_expiry) - 7) < 0.01

    grants_to_b_before = rc.grant_count(user_b)

    # RevenueCat recovers; the redelivery completes only the outstanding half.
    rc.fail_grants_for.clear()
    rc.fail_extends_for.clear()
    resp = send_webhook(client, purchase_event(user_b, event_id="evt-partial"))
    assert resp.status_code == 200
    assert resp.get_json()["status"] == "rewarded"

    assert rc.grant_count(user_b) == grants_to_b_before, "referred side was re-granted on retry"
    assert abs(days_between(rc.entitlement_expiry(user_a), a_expiry) - 7) < 0.01
    assert abs(days_between(rc.entitlement_expiry(user_b), b_expiry) - 7) < 0.01
    assert server.referrals.find_one({})["status"] == "REWARDED"


def test_crash_between_grant_and_record_does_not_double_extend():
    """The nastiest window: RevenueCat applied the grant but our write never
    landed. The persisted target is what makes the retry a no-op rather than a
    second 7 days."""
    client = reset_world()
    now = server.utcnow()
    a_expiry, b_expiry = now + timedelta(days=16), now + timedelta(days=30)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, b_expiry)

    send_webhook(client, purchase_event(user_b, event_id="evt-crash"))
    referral = server.referrals.find_one({})

    # Simulate losing only the "granted" bookkeeping for the referrer.
    server.referrals.update_one({"_id": referral["_id"]},
                                {"$set": {"referrer_reward_granted_at": None,
                                          "status": "QUALIFIED"}})
    server.process_referral_reward(server.referrals.find_one({}))

    assert abs(days_between(rc.entitlement_expiry(user_a), a_expiry) - 7) < 0.01, \
        "replayed grant must reuse the stored absolute target"


def test_naive_datetime_from_mongo_is_handled():
    """Real MongoDB returns naive UTC datetimes; mongomock preserves tzinfo. The
    retry path must survive the real driver's behaviour."""
    client = reset_world()
    now = server.utcnow()
    a_expiry, b_expiry = now + timedelta(days=16), now + timedelta(days=30)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, b_expiry)

    rc.fail_grants_for.add(user_a)
    rc.fail_extends_for.add(user_a)
    send_webhook(client, purchase_event(user_b, event_id="evt-naive"))
    referral = server.referrals.find_one({})
    target = referral["referrer_target_expires_at"]
    server.referrals.update_one(
        {"_id": referral["_id"]},
        {"$set": {"referrer_target_expires_at": target.replace(tzinfo=None)}})

    rc.fail_grants_for.clear()
    rc.fail_extends_for.clear()
    server.process_referral_reward(server.referrals.find_one({}))
    assert abs(days_between(rc.entitlement_expiry(user_a), a_expiry) - 7) < 0.01


def test_expired_subscription_starts_window_now():
    client = reset_world()
    now = server.utcnow()
    a_expiry = now - timedelta(days=40)       # referrer lapsed long ago
    b_expiry = now + timedelta(days=30)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, b_expiry)

    send_webhook(client, purchase_event(user_b))
    granted = rc.entitlement_expiry(user_a)
    assert abs(days_between(granted, now) - 7) < 0.05, \
        "an expired subscriber should get 7 days from now, not 7 days from a past date"
    assert granted > now


def test_annual_subscription_gets_exactly_seven_days():
    """The referrer is the side that receives days, so annual is tested there."""
    client = reset_world()
    now = server.utcnow()
    a_expiry = now + timedelta(days=365)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, now + timedelta(days=30))
    send_webhook(client, purchase_event(user_b))
    assert abs(days_between(rc.entitlement_expiry(user_a), a_expiry) - 7) < 0.01
    assert abs(days_between(rc.store_expiry(user_a), a_expiry) - 7) < 0.01


def test_cancelled_but_still_active_extends_from_expiry():
    client = reset_world()
    now = server.utcnow()
    a_expiry = now + timedelta(days=3)        # cancelled, access ends in 3 days
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, now + timedelta(days=30))
    send_webhook(client, purchase_event(user_b))
    assert abs(days_between(rc.entitlement_expiry(user_a), a_expiry) - 7) < 0.01


def test_lifetime_entitlement_is_recorded_not_extended():
    client = reset_world()
    now = server.utcnow()
    user_a, token_a = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    user_b, token_b = make_user(client, "b@example.com")
    rc.set_store_subscription(user_a, None, lifetime=True)
    client.post("/referrals/apply", json={"code": code}, headers=auth(token_b))
    rc.set_store_subscription(user_b, now + timedelta(days=30))

    resp = send_webhook(client, purchase_event(user_b))
    assert resp.get_json()["status"] == "rewarded"
    referral = server.referrals.find_one({})
    assert referral["status"] == "REWARDED"
    assert referral["referrer_reward_mode"] == "lifetime"


def test_trial_purchase_qualifies_by_default():
    client = reset_world()
    now = server.utcnow()
    a_expiry, b_expiry = now + timedelta(days=16), now + timedelta(days=7)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, b_expiry)
    resp = send_webhook(client, purchase_event(user_b, period="TRIAL"))
    assert resp.get_json()["status"] == "rewarded"
    assert abs(days_between(rc.entitlement_expiry(user_a), a_expiry) - 7) < 0.01


def test_trial_can_be_excluded_by_config():
    client = reset_world()
    server.REFERRAL_QUALIFY_ON_TRIAL = False
    now = server.utcnow()
    a_expiry, b_expiry = now + timedelta(days=16), now + timedelta(days=7)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, b_expiry)

    resp = send_webhook(client, purchase_event(user_b, event_id="e1", period="TRIAL"))
    assert resp.get_json()["status"] == "not_qualifying"
    assert server.referrals.find_one({})["status"] == "PENDING"

    resp = send_webhook(client, purchase_event(user_b, event_id="e2",
                                               kind="RENEWAL", period="NORMAL"))
    assert resp.get_json()["status"] == "rewarded"


def test_renewal_does_not_qualify_by_default():
    client = reset_world()
    now = server.utcnow()
    user_a, _, user_b, _ = _setup_qualified_pair(client, now + timedelta(days=16),
                                                 now + timedelta(days=30))
    resp = send_webhook(client, purchase_event(user_b, kind="RENEWAL"))
    assert resp.get_json()["status"] == "not_qualifying"
    assert server.referrals.find_one({})["status"] == "PENDING"


def test_sandbox_can_be_blocked():
    client = reset_world()
    server.REFERRAL_ALLOW_SANDBOX = False
    now = server.utcnow()
    _, _, user_b, _ = _setup_qualified_pair(client, now + timedelta(days=16),
                                            now + timedelta(days=30))
    resp = send_webhook(client, purchase_event(user_b, environment="SANDBOX"))
    assert resp.get_json()["status"] == "not_qualifying"


def test_code_applied_just_after_purchase_still_pays_out():
    """The race: the purchase webhook lands before /referrals/apply does.
    RevenueCat never resends a settled event, so the apply has to notice."""
    client = reset_world()
    now = server.utcnow()
    user_a, token_a = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    user_b, token_b = make_user(client, "b@example.com")
    rc.set_store_subscription(user_a, now + timedelta(days=16))
    rc.set_store_subscription(user_b, now + timedelta(days=30))

    assert send_webhook(client, purchase_event(user_b)).get_json()["status"] == "no_referral"

    resp = client.post("/referrals/apply", json={"code": code}, headers=auth(token_b))
    assert resp.status_code == 201, resp.get_json()
    assert resp.get_json()["referral"]["status"] == "REWARDED"
    assert abs(days_between(rc.entitlement_expiry(user_a), now + timedelta(days=16)) - 7) < 0.01
    assert rc.entitlement_expiry(user_b) == now + timedelta(days=30)


def test_long_standing_subscriber_still_cannot_apply():
    """The same grace window must not become a loophole: an old purchase event
    is outside it, so the already-subscribed rule still bites."""
    client = reset_world()
    now = server.utcnow()
    _, token_a = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    user_b, token_b = make_user(client, "b@example.com")
    rc.set_store_subscription(user_b, now + timedelta(days=30))

    send_webhook(client, purchase_event(user_b))
    server.revenuecat_events.update_one(
        {}, {"$set": {"received_at": now - timedelta(days=40)}})

    resp = client.post("/referrals/apply", json={"code": code}, headers=auth(token_b))
    assert resp.status_code == 409
    assert resp.get_json()["reason"] == "already_subscribed"


def test_purchase_without_referral_is_a_clean_noop():
    client = reset_world()
    user_a, _ = make_user(client, "a@example.com")
    rc.set_store_subscription(user_a, server.utcnow() + timedelta(days=30))
    resp = send_webhook(client, purchase_event(user_a))
    assert resp.status_code == 200
    assert resp.get_json()["status"] == "no_referral"


def test_unknown_customer_is_ignored_not_retried():
    client = reset_world()
    resp = send_webhook(client, purchase_event("$RCAnonymousID:nobody"))
    assert resp.status_code == 200
    assert resp.get_json()["status"] == "ignored"


def test_webhook_requires_the_shared_secret():
    client = reset_world()
    _, _, user_b, _ = _setup_qualified_pair(client, None, server.utcnow() + timedelta(days=30))
    assert send_webhook(client, purchase_event(user_b), token="nope").status_code == 401
    assert client.post("/webhooks/revenuecat", json=purchase_event(user_b)).status_code == 401
    assert server.referrals.find_one({})["status"] == "PENDING"


def test_anonymous_alias_maps_to_the_right_user():
    """Installs that purchased before logIn shipped stay anonymous at RevenueCat;
    after logIn that id survives as an alias and must still resolve."""
    client = reset_world()
    now = server.utcnow()
    user_a, token_a = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    user_b, token_b = make_user(client, "b@example.com")
    client.post("/referrals/apply", json={"code": code}, headers=auth(token_b))

    anon = "$RCAnonymousID:8f3a11"
    assert client.post("/revenuecat/link", json={"app_user_id": anon},
                       headers=auth(token_b)).status_code == 200

    rc.set_store_subscription(user_a, now + timedelta(days=16))
    rc.set_store_subscription(anon, now + timedelta(days=30))

    resp = send_webhook(client, purchase_event(anon, aliases=[anon, user_b]))
    assert resp.get_json()["status"] == "rewarded", resp.get_json()
    assert abs(days_between(rc.entitlement_expiry(user_a), now + timedelta(days=16)) - 7) < 0.01


def test_existing_subscriber_cannot_apply_a_code():
    client = reset_world()
    _, token_a = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    user_b, token_b = make_user(client, "b@example.com")
    rc.set_store_subscription(user_b, server.utcnow() + timedelta(days=30))

    resp = client.post("/referrals/apply", json={"code": code}, headers=auth(token_b))
    assert resp.status_code == 409
    assert resp.get_json()["reason"] == "already_subscribed"
    assert server.referrals.count_documents({}) == 0


def test_revenuecat_outage_does_not_block_applying_a_code():
    client = reset_world()
    _, token_a = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    _, token_b = make_user(client, "b@example.com")
    rc.fail_next_get = True
    assert client.post("/referrals/apply", json={"code": code},
                       headers=auth(token_b)).status_code == 201


def test_duration_fallback_used_only_where_it_is_equivalent():
    """If RevenueCat rejects the absolute form, `duration: weekly` is only the
    same thing for a user with nothing to extend. For an active subscriber it
    would grant *less* time than they already have, so it must not be used."""
    client = reset_world()
    now = server.utcnow()
    server.REFERRAL_USE_SUBSCRIPTION_EXTENSION = False   # promo path under test
    server.REFERRAL_REWARD_REFERRED_USER = True          # needs two grantable sides
    rc.reject_absolute = True
    # Referrer lapsed (target == now + 7d, so the named duration is equivalent),
    # referred is mid-subscription (target == expiry + 7d, so it is not).
    user_a, _, user_b, _ = _setup_qualified_pair(client, now - timedelta(days=5),
                                                 now + timedelta(days=30))
    resp = send_webhook(client, purchase_event(user_b))

    assert resp.status_code == 500, "the un-grantable side must stay retryable"
    referral = server.referrals.find_one({})
    assert referral["status"] == "QUALIFIED"
    assert referral["referrer_reward_granted_at"] is not None, "lapsed side is equivalent, grant it"
    assert abs(days_between(rc.entitlement_expiry(user_a), now) - 7) < 0.05
    assert referral["referred_reward_granted_at"] is None, "active side must not be granted wrong"
    assert "400" in referral["referred_reward_error"]

    # Once RevenueCat accepts absolute times again, the retry completes it.
    rc.reject_absolute = False
    server.process_referral_reward(server.referrals.find_one({}))
    assert server.referrals.find_one({})["status"] == "REWARDED"
    assert abs(days_between(rc.entitlement_expiry(user_b), now + timedelta(days=30)) - 7) < 0.01


def test_referral_me_reports_totals_and_history():
    client = reset_world()
    now = server.utcnow()
    user_a, token_a = make_user(client, "a@example.com", "Alice Smith")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    rc.set_store_subscription(user_a, now + timedelta(days=16))

    for email, name in (("b@example.com", "Bob Jones"), ("c@example.com", "Cara Diaz")):
        _, token = make_user(client, email, name)
        client.post("/referrals/apply", json={"code": code}, headers=auth(token))

    users_b = server.users.find_one({"email": "b@example.com"})
    rc.set_store_subscription(str(users_b["_id"]), now + timedelta(days=30))
    send_webhook(client, purchase_event(str(users_b["_id"])))

    info = client.get("/referrals/me", headers=auth(token_a)).get_json()
    assert info["total_referrals"] == 2
    assert info["completed_referrals"] == 1
    assert info["total_days_earned"] == 7
    statuses = {r["name"]: r["status"] for r in info["referrals"]}
    assert statuses == {"Bob": "REWARDED", "Cara": "PENDING"}
    # First names only — no surnames, no email addresses.
    assert all("@" not in (r["name"] or "") for r in info["referrals"])

    referred_view = client.get("/referrals/me", headers=auth(
        make_user(client, "d@example.com")[1])).get_json()
    assert referred_view["applied_code"] is None


def test_referred_user_is_not_told_they_earned_days():
    """Their benefit was the discounted paywall. Reporting 7 days would be a lie
    they'd notice the first time they checked their renewal date."""
    client = reset_world()
    now = server.utcnow()
    user_a, _, user_b, token_b = _setup_qualified_pair(client, now + timedelta(days=16),
                                                       now + timedelta(days=30))
    send_webhook(client, purchase_event(user_b))
    info = client.get("/referrals/me", headers=auth(token_b)).get_json()
    assert info["applied_status"] == "REWARDED"
    assert info["total_days_earned"] == 0
    assert info["total_referrals"] == 0     # B referred nobody


def test_deleted_referrer_settles_cleanly():
    """Nothing to grant, but the referral must still reach a final state rather
    than retrying a deleted account forever."""
    client = reset_world()
    now = server.utcnow()
    user_a, _, user_b, _ = _setup_qualified_pair(client, now + timedelta(days=16),
                                                 now + timedelta(days=30))
    server.users.update_one({"_id": server.ObjectId(user_a)}, {"$set": {"is_deleted": True}})
    resp = send_webhook(client, purchase_event(user_b))
    assert resp.get_json()["status"] == "rewarded"
    assert rc.extend_calls(user_a) == []
    referral = server.referrals.find_one({})
    assert referral["status"] == "REWARDED"
    assert referral["referrer_reward_mode"] == "skipped_deleted"


def test_existing_endpoints_still_work():
    """Backward compatibility: referrals must not disturb anything already there."""
    client = reset_world()
    user_id, token = make_user(client, "a@example.com", "Alice")

    assert client.get("/health").status_code == 200
    me = client.get("/me", headers=auth(token)).get_json()["user"]
    assert me["email"] == "a@example.com" and me["name"] == "Alice"
    assert me["referral_code"], "referral_code should ride along on /me"

    assert client.post("/weight", json={"weight_kg": 88.5},
                       headers=auth(token)).status_code == 201
    assert len(client.get("/weight", headers=auth(token)).get_json()["logs"]) == 1
    assert client.post("/auth/check-email",
                       json={"email": "a@example.com"}).get_json()["exists"] is True
    assert client.post("/auth/login",
                       json={"email": "a@example.com", "password": "pw"}).status_code == 200
    assert client.post("/feedback", json={"type": "problem", "message": "hi"},
                       headers=auth(token)).status_code == 201

    dup = client.post("/auth/signup", json={"email": "a@example.com", "password": "pw"})
    assert dup.status_code == 409
    assert "email" in dup.get_json()["error"]



# ── Subscription extension: does the real billing date move? ───────────────

def test_billing_date_actually_moves_for_active_subscriber():
    """The whole point of the feature. A promotional entitlement would leave the
    store expiry untouched; an extension moves it, so Apple charges 7 days later."""
    client = reset_world()
    now = server.utcnow()
    renews_on = now + timedelta(days=16)
    user_a, _, user_b, _ = _setup_qualified_pair(client, renews_on, now + timedelta(days=30))

    assert send_webhook(client, purchase_event(user_b)).get_json()["status"] == "rewarded"

    # store_expires IS the billing date in the model.
    assert abs(days_between(rc.store_expiry(user_a), renews_on) - 7) < 0.01, \
        "referrer's billing date did not move"
    assert rc.extend_calls(user_a) == [7], f"expected one 7-day extend, got {rc.extend_calls(user_a)}"

    assert rc.extend_calls(user_b) == [], "referred user gets a discount, not days"
    referral = server.referrals.find_one({})
    assert referral["referrer_reward_mode"] == "extend"
    assert referral["referred_reward_mode"] == "discounted_paywall"


def test_extension_is_recorded_against_the_yearly_cap():
    client = reset_world()
    now = server.utcnow()
    user_a, _, user_b, _ = _setup_qualified_pair(client, now + timedelta(days=16),
                                                 now + timedelta(days=30))
    send_webhook(client, purchase_event(user_b))
    doc = server.users.find_one({"_id": server.ObjectId(user_a)})
    assert len(doc.get("rc_extensions", [])) == 1


def test_yearly_cap_falls_back_to_promotional():
    """Apple allows two per customer per year. The third reward must still land —
    as access rather than a moved billing date."""
    client = reset_world()
    now = server.utcnow()
    renews_on = now + timedelta(days=16)
    user_a, _, user_b, _ = _setup_qualified_pair(client, renews_on, now + timedelta(days=30))

    # Pretend this referrer already used both extensions this year.
    server.users.update_one({"_id": server.ObjectId(user_a)},
                            {"$set": {"rc_extensions": [now - timedelta(days=10),
                                                        now - timedelta(days=20)]}})
    send_webhook(client, purchase_event(user_b))

    assert rc.extend_calls(user_a) == [], "must not attempt a third extension"
    assert rc.store_expiry(user_a) == renews_on, "billing date must be untouched"
    # ...but they still get the 7 days of access.
    assert abs(days_between(rc.entitlement_expiry(user_a), renews_on) - 7) < 0.01
    assert server.referrals.find_one({})["referrer_reward_mode"] == "promo"
    assert server.referrals.find_one({})["status"] == "REWARDED"


def test_expired_extension_stamps_do_not_count():
    client = reset_world()
    now = server.utcnow()
    user_a, _, user_b, _ = _setup_qualified_pair(client, now + timedelta(days=16),
                                                 now + timedelta(days=30))
    server.users.update_one({"_id": server.ObjectId(user_a)},
                            {"$set": {"rc_extensions": [now - timedelta(days=400),
                                                        now - timedelta(days=500)]}})
    send_webhook(client, purchase_event(user_b))
    assert rc.extend_calls(user_a) == [7], "year-old extensions should not block a new one"


def test_referrer_on_a_free_trial_falls_back_to_promo():
    """Apple refuses to extend a subscription inside a free offer period, so a
    referrer who is still trialling gets access days instead of a moved bill."""
    client = reset_world()
    now = server.utcnow()
    trial_ends = now + timedelta(days=3)
    user_a, token_a = make_user(client, "a@example.com")
    code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
    user_b, token_b = make_user(client, "b@example.com")
    rc.set_store_subscription(user_a, trial_ends, period_type="trial")
    client.post("/referrals/apply", json={"code": code}, headers=auth(token_b))
    rc.set_store_subscription(user_b, now + timedelta(days=30))

    assert send_webhook(client, purchase_event(user_b)).get_json()["status"] == "rewarded"

    assert rc.extend_calls(user_a) == [], "must not try to extend a trial"
    assert rc.store_expiry(user_a) == trial_ends, "trial end must be untouched"
    assert abs(days_between(rc.entitlement_expiry(user_a), trial_ends) - 7) < 0.01
    assert server.referrals.find_one({})["referrer_reward_mode"] == "promo"


def test_ineligible_states_fall_back_to_promo():
    now = server.utcnow()
    cases = {
        "billing_retry": dict(billing_issues=now - timedelta(days=1)),
        "grace_past":    dict(grace_period_expires=now - timedelta(days=1)),
        "not_app_store": dict(store="play_store"),
        "no_txn":        dict(transaction_id=None),
    }
    for name, kwargs in cases.items():
        client = reset_world()
        renews_on = now + timedelta(days=16)
        user_a, token_a = make_user(client, "a@example.com")
        code = client.get("/referrals/me", headers=auth(token_a)).get_json()["referral_code"]
        user_b, token_b = make_user(client, "b@example.com")
        rc.set_store_subscription(user_a, renews_on, **kwargs)
        client.post("/referrals/apply", json={"code": code}, headers=auth(token_b))
        rc.set_store_subscription(user_b, now + timedelta(days=30))

        assert send_webhook(client, purchase_event(user_b)).get_json()["status"] == "rewarded", name
        assert rc.extend_calls(user_a) == [], f"{name}: should not have attempted an extend"
        assert rc.store_expiry(user_a) == renews_on, f"{name}: billing date moved"
        assert abs(days_between(rc.entitlement_expiry(user_a), renews_on) - 7) < 0.01, name
        assert server.referrals.find_one({})["referrer_reward_mode"] == "promo", name


def test_extension_rejected_by_apple_falls_back_to_promo():
    client = reset_world()
    now = server.utcnow()
    renews_on = now + timedelta(days=16)
    user_a, _, user_b, _ = _setup_qualified_pair(client, renews_on, now + timedelta(days=30))
    rc.fail_extends_for.add(user_a)

    assert send_webhook(client, purchase_event(user_b)).get_json()["status"] == "rewarded"
    assert rc.store_expiry(user_a) == renews_on
    assert abs(days_between(rc.entitlement_expiry(user_a), renews_on) - 7) < 0.01
    assert server.referrals.find_one({})["referrer_reward_mode"] == "promo"


def test_duplicate_webhook_does_not_double_extend_billing_date():
    """The critical one. `extend_by_days` is relative, so a naive retry would add
    another 7 days to the real billing date."""
    client = reset_world()
    now = server.utcnow()
    renews_on = now + timedelta(days=16)
    user_a, _, user_b, _ = _setup_qualified_pair(client, renews_on, now + timedelta(days=30))

    for _ in range(5):
        send_webhook(client, purchase_event(user_b, event_id="evt-dup-extend"))

    assert abs(days_between(rc.store_expiry(user_a), renews_on) - 7) < 0.01, \
        f"billing date extended more than once: {rc.extend_calls(user_a)}"
    assert rc.extend_calls(user_a) == [7]


def test_replayed_grant_after_lost_bookkeeping_does_not_double_extend():
    """RevenueCat applied the extension but our write never landed. The persisted
    absolute target is what makes the replay a no-op."""
    client = reset_world()
    now = server.utcnow()
    renews_on = now + timedelta(days=16)
    user_a, _, user_b, _ = _setup_qualified_pair(client, renews_on, now + timedelta(days=30))
    send_webhook(client, purchase_event(user_b, event_id="evt-x"))

    referral = server.referrals.find_one({})
    server.referrals.update_one({"_id": referral["_id"]},
                                {"$set": {"referrer_reward_granted_at": None,
                                          "status": "QUALIFIED"}})
    server.process_referral_reward(server.referrals.find_one({}))

    assert rc.extend_calls(user_a) == [7], "replay issued a second extension"
    assert abs(days_between(rc.store_expiry(user_a), renews_on) - 7) < 0.01
    assert server.referrals.find_one({})["referrer_reward_mode"] == "already_applied"


def test_partial_extension_is_topped_up_not_repeated():
    """If an earlier attempt moved the date only part of the way, the retry closes
    the remaining gap rather than adding a fresh 7 days."""
    client = reset_world()
    now = server.utcnow()
    renews_on = now + timedelta(days=16)
    user_a, _, user_b, _ = _setup_qualified_pair(client, renews_on, now + timedelta(days=30))

    rc.fail_extends_for.add(user_a)
    rc.fail_grants_for.add(user_a)
    send_webhook(client, purchase_event(user_b, event_id="evt-partial-ext"))
    assert server.referrals.find_one({})["referrer_reward_granted_at"] is None

    # Simulate 3 of the 7 days having landed before the failure.
    rc.subscribers[user_a]["store_expires"] = renews_on + timedelta(days=3)
    rc.fail_extends_for.clear()
    rc.fail_grants_for.clear()
    server.process_referral_reward(server.referrals.find_one({}))

    assert abs(days_between(rc.store_expiry(user_a), renews_on) - 7) < 0.05, \
        f"expected top-up to exactly +7, calls={rc.extend_calls(user_a)}"
    assert rc.extend_calls(user_a)[-1] == 4, f"should have asked for 4 more days, got {rc.extend_calls(user_a)}"


def test_extension_can_be_disabled_by_config():
    client = reset_world()
    server.REFERRAL_USE_SUBSCRIPTION_EXTENSION = False
    now = server.utcnow()
    renews_on = now + timedelta(days=16)
    user_a, _, user_b, _ = _setup_qualified_pair(client, renews_on, now + timedelta(days=30))
    send_webhook(client, purchase_event(user_b))
    assert rc.extend_calls(user_a) == []
    assert rc.store_expiry(user_a) == renews_on
    assert server.referrals.find_one({})["referrer_reward_mode"] == "promo"


def test_transaction_id_is_harvested_from_webhooks():
    """A referrer has no webhook in flight when their reward is granted, so the id
    has to come from one we saw earlier."""
    client = reset_world()
    now = server.utcnow()
    user_a, token_a = make_user(client, "a@example.com")
    rc.set_store_subscription(user_a, now + timedelta(days=16), transaction_id=None)
    send_webhook(client, purchase_event(user_a, event_id="seed-txn"))
    doc = server.users.find_one({"_id": server.ObjectId(user_a)})
    assert doc.get("rc_transaction_id") == "txn-webhook-1"



def test_referred_user_benefit_is_the_discounted_paywall():
    """The default policy end to end: the referrer is granted, the referred user
    is settled as having already received their benefit at the paywall."""
    client = reset_world()
    now = server.utcnow()
    a_expiry, b_expiry = now + timedelta(days=16), now + timedelta(days=30)
    user_a, token_a, user_b, token_b = _setup_qualified_pair(client, a_expiry, b_expiry)

    assert send_webhook(client, purchase_event(user_b)).get_json()["status"] == "rewarded"

    referral = server.referrals.find_one({})
    assert referral["status"] == "REWARDED"
    assert referral["referred_reward_mode"] == "discounted_paywall"
    assert rc.extend_calls(user_b) == []
    assert rc.entitlement_expiry(user_b) == b_expiry, "referred user's dates must not move"

    # The referrer really is paid.
    assert abs(days_between(rc.store_expiry(user_a), a_expiry) - 7) < 0.01
    assert client.get("/referrals/me", headers=auth(token_a)).get_json()["total_days_earned"] == 7
    assert client.get("/referrals/me", headers=auth(token_b)).get_json()["total_days_earned"] == 0


def test_two_sided_policy_still_works_when_enabled():
    client = reset_world()
    server.REFERRAL_REWARD_REFERRED_USER = True
    now = server.utcnow()
    a_expiry, b_expiry = now + timedelta(days=16), now + timedelta(days=30)
    user_a, _, user_b, _ = _setup_qualified_pair(client, a_expiry, b_expiry)
    send_webhook(client, purchase_event(user_b))
    assert abs(days_between(rc.store_expiry(user_a), a_expiry) - 7) < 0.01
    assert abs(days_between(rc.store_expiry(user_b), b_expiry) - 7) < 0.01


# ── Runner ─────────────────────────────────────────────────────────────────

def main() -> int:
    tests = [(name, fn) for name, fn in sorted(globals().items())
             if name.startswith("test_") and callable(fn)]
    passed, failed = 0, []
    for name, fn in tests:
        try:
            fn()
        except Exception:  # noqa: BLE001
            failed.append((name, traceback.format_exc()))
            print(f"FAIL  {name}")
        else:
            passed += 1
            print(f"ok    {name}")

    print(f"\n{passed}/{len(tests)} passed")
    for name, tb in failed:
        print(f"\n─── {name} " + "─" * (60 - len(name)) + f"\n{tb}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
