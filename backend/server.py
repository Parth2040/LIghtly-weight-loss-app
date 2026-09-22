"""
Light: Weight Loss Tracker — backend API.

A Flask + MongoDB server for the iOS app. It owns:
  * Accounts        — email/password auth, onboarding profile, soft delete.
  * Weight logs      — weigh-ins + progress photos, timestamped in UTC.
  * AI coach          — chat that pulls the user's profile + recent weigh-ins
                        into the system prompt. Gemini primary, GPT fallback.

Everything the app stored locally in UserDefaults now has a home here. Weights
are canonical in kilograms (the app converts to lbs for display); all timestamps
are timezone-aware UTC.

Config lives in `.env` (see the file in this directory). Run with:
    pip install -r requirements.txt
    python server.py
"""

from __future__ import annotations

import hmac
import html
import io
import json
import math
import os
import secrets
import threading
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timezone, timedelta
from functools import wraps

import jwt
from bson import ObjectId
from bson.errors import InvalidId
from dotenv import load_dotenv
from flask import Flask, jsonify, request, send_file, g
from flask_cors import CORS
from gridfs import GridFS
from pymongo import ASCENDING, MongoClient
from pymongo.errors import DuplicateKeyError

load_dotenv()

# ── Config ────────────────────────────────────────────────────────────────

JWT_SECRET = os.getenv("JWT_SECRET", "change-me")
JWT_EXP_HOURS = int(os.getenv("JWT_EXP_HOURS", "720"))
MONGODB_URI = os.getenv("MONGODB_URI", "mongodb://localhost:27017")
MONGODB_DB = os.getenv("MONGODB_DB", "light")

GEMINI_API_KEY = os.getenv("GEMINI_API_KEY", "")
GEMINI_MODEL = os.getenv("GEMINI_MODEL", "gemini-3-flash")
OPENAI_API_KEY = os.getenv("OPENAI_API_KEY", "")
OPENAI_MODEL = os.getenv("OPENAI_MODEL", "gpt-5.4-mini")

# Operator alerts over Telegram. Both must be set or notifications are skipped
# entirely, so local runs and any deploy without them behave exactly as before.
TELEGRAM_BOT_TOKEN = os.getenv("TELEGRAM_BOT_TOKEN", "")
TELEGRAM_CHAT_ID = os.getenv("TELEGRAM_CHAT_ID", "")

# ── RevenueCat (subscriptions + the referral reward) ──────────────────────
#
# The v1 *secret* key (`sk_...`), not the public SDK key that ships in the app.
# Without it the referral relationship still records fine and rewards simply stay
# retryable — see `grant_referral_side`.
REVENUECAT_SECRET_KEY = os.getenv("REVENUECAT_SECRET_KEY", "").strip()
REVENUECAT_API_BASE = os.getenv("REVENUECAT_API_BASE", "https://api.revenuecat.com/v1").rstrip("/")
# Must match the entitlement identifier the app checks (SubscriptionManager).
REVENUECAT_ENTITLEMENT_ID = os.getenv("REVENUECAT_ENTITLEMENT_ID", "Weight Loss App Pro")
# The exact string configured in RevenueCat → Integrations → Webhooks →
# "Authorization header value". Unset means the webhook refuses everything.
REVENUECAT_WEBHOOK_AUTH = os.getenv("REVENUECAT_WEBHOOK_AUTH", "").strip()

# ── Referrals ─────────────────────────────────────────────────────────────
REFERRAL_REWARD_DAYS = int(os.getenv("REFERRAL_REWARD_DAYS", "7"))
# Whether a free trial counts as the qualifying purchase. True mirrors how the
# paywall actually converts; flip to false to require a paid renewal first.
REFERRAL_QUALIFY_ON_TRIAL = os.getenv("REFERRAL_QUALIFY_ON_TRIAL", "true").lower() != "false"
# Sandbox purchases are free and unlimited, so they're a fraud vector. Left on so
# TestFlight/sandbox verification works; turn it off once you've verified in prod.
REFERRAL_ALLOW_SANDBOX = os.getenv("REFERRAL_ALLOW_SANDBOX", "true").lower() != "false"
# Prefer moving Apple's actual renewal (billing) date over granting a parallel
# promotional entitlement. A promotional entitlement never changes when the
# customer is charged, so for an active subscriber it is effectively invisible —
# their subscription renews on schedule and covers the bonus window anyway.
REFERRAL_USE_SUBSCRIPTION_EXTENSION = (
    os.getenv("REFERRAL_USE_SUBSCRIPTION_EXTENSION", "true").lower() != "false"
)
# Apple's reason code: 0 Undeclared, 1 Customer Satisfaction, 2 Other,
# 3 Service Issue/Outage. A referral reward is goodwill, so 1.
REVENUECAT_EXTEND_REASON_CODE = int(os.getenv("REVENUECAT_EXTEND_REASON_CODE", "1"))
# Apple caps renewal-date extensions per customer per year. We track our own
# grants and stop before hitting it, so the cap degrades to a promotional
# entitlement rather than an opaque API rejection.
REFERRAL_MAX_EXTENSIONS_PER_YEAR = int(os.getenv("REFERRAL_MAX_EXTENSIONS_PER_YEAR", "2"))

# Who actually receives bonus days. The referred user's benefit is a *discounted
# paywall* shown before they buy, not days added afterwards — so by default only
# the referrer is rewarded. Set true to make the reward two-sided again.
REFERRAL_REWARD_REFERRED_USER = (
    os.getenv("REFERRAL_REWARD_REFERRED_USER", "false").lower() == "true"
)

KG_TO_LBS = 2.20462

# ── App / DB init ─────────────────────────────────────────────────────────

app = Flask(__name__)
CORS(app)

client = MongoClient(MONGODB_URI)
db = client[MONGODB_DB]
fs = GridFS(db)  # progress photos are stored as binary in GridFS

users = db.users
weight_logs = db.weight_logs
chat_messages = db.chat_messages
feedback = db.feedback
referrals = db.referrals
revenuecat_events = db.revenuecat_events


def ensure_indexes() -> None:
    """Create indexes once at startup. Safe to call repeatedly. Tolerates an
    unreachable database (e.g. before real Mongo credentials are wired up) so the
    server can still boot for local development.

    The referral indexes are not just for speed — three of them are the *only*
    thing standing between a retried webhook and a double reward, so they are
    enforcement, not optimisation. See the referral section for why each exists.
    """
    try:
        users.create_index([("email", ASCENDING)], unique=True)
        weight_logs.create_index([("user_id", ASCENDING), ("logged_at", ASCENDING)])
        chat_messages.create_index([("user_id", ASCENDING), ("created_at", ASCENDING)])
        feedback.create_index([("user_id", ASCENDING), ("created_at", ASCENDING)])

        # One code per user, globally unique. Sparse because accounts created
        # before referrals existed have no `referral_code` field at all, and a
        # plain unique index would collide them all on null.
        users.create_index([("referral_code", ASCENDING)], unique=True, sparse=True)
        # RevenueCat customer -> our user. Sparse for the same reason.
        users.create_index([("rc_app_user_id", ASCENDING)], sparse=True)

        # A user can be referred exactly once, ever. This is the database-level
        # enforcement of "one referral code per account" and of "a reward can only
        # be granted once for a referrer/referred pair" — a concurrent double
        # apply loses to a DuplicateKeyError rather than creating two rows.
        referrals.create_index([("referred_user_id", ASCENDING)], unique=True)
        referrals.create_index([("referrer_user_id", ASCENDING), ("created_at", ASCENDING)])
        referrals.create_index([("status", ASCENDING)])

        # Webhook replay protection: the RevenueCat event id *is* the _id, so a
        # redelivery is a DuplicateKeyError on insert rather than a second reward.
        revenuecat_events.create_index([("app_user_id", ASCENDING)])
        revenuecat_events.create_index([("received_at", ASCENDING)])
    except Exception as exc:  # noqa: BLE001
        app.logger.warning("Could not create indexes (is MongoDB reachable?): %s", exc)


# ── Helpers ───────────────────────────────────────────────────────────────

def utcnow() -> datetime:
    """Timezone-aware current UTC time — the single source of truth for timing."""
    return datetime.now(timezone.utc)


def as_iso(dt: datetime | None) -> str | None:
    """Serialize a datetime to an ISO-8601 UTC string, e.g. 2026-07-05T14:03:00+00:00."""
    if dt is None:
        return None
    if dt.tzinfo is None:  # Mongo hands back naive UTC datetimes
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc).isoformat()


def issue_token(user_id: str) -> str:
    payload = {
        "sub": str(user_id),
        "iat": utcnow(),
        "exp": utcnow() + timedelta(hours=JWT_EXP_HOURS),
    }
    return jwt.encode(payload, JWT_SECRET, algorithm="HS256")


def require_auth(fn):
    """Route decorator: validates the Bearer token and loads the (non-deleted) user
    into flask.g. Rejects tokens for accounts that have been soft-deleted."""

    @wraps(fn)
    def wrapper(*args, **kwargs):
        header = request.headers.get("Authorization", "")
        if not header.startswith("Bearer "):
            return jsonify(error="Missing bearer token"), 401
        token = header.split(" ", 1)[1].strip()
        try:
            payload = jwt.decode(token, JWT_SECRET, algorithms=["HS256"])
        except jwt.ExpiredSignatureError:
            return jsonify(error="Token expired"), 401
        except jwt.InvalidTokenError:
            return jsonify(error="Invalid token"), 401

        try:
            user = users.find_one({"_id": ObjectId(payload["sub"]), "is_deleted": False})
        except (InvalidId, KeyError):
            user = None
        if user is None:
            return jsonify(error="Account not found or deleted"), 401

        g.user = user
        g.user_id = user["_id"]
        return fn(*args, **kwargs)

    return wrapper


def public_user(user: dict) -> dict:
    """Shape a user document for API responses (never leak the password)."""
    return {
        "id": str(user["_id"]),
        "email": user.get("email"),
        "name": user.get("name"),
        "gender": user.get("gender"),
        "birth_date": user.get("birth_date"),
        "height_cm": user.get("height_cm"),
        "diet": user.get("diet"),
        "weigh_frequency": user.get("weigh_frequency"),
        "exercise_frequency": user.get("exercise_frequency"),
        "start_weight_kg": user.get("start_weight_kg"),
        "current_weight_kg": user.get("current_weight_kg"),
        "previous_weight_kg": user.get("previous_weight_kg"),
        "goal_weight_kg": user.get("goal_weight_kg"),
        "goal_date": user.get("goal_date"),
        "weight_barriers": user.get("weight_barriers", []),
        "accomplishments": user.get("accomplishments", []),
        "quit_before": user.get("quit_before"),
        "quit_count": user.get("quit_count"),
        "unhappy_with_weight": user.get("unhappy_with_weight"),
        "unhappy_duration": user.get("unhappy_duration"),
        "nothing_changes_feeling": user.get("nothing_changes_feeling", []),
        "health_problems": user.get("health_problems", []),
        "wants_to_lose_weight": user.get("wants_to_lose_weight"),
        "onboarding_completed": user.get("onboarding_completed", False),
        # Present from signup onward. Absent for accounts created before
        # referrals shipped — those get one lazily on first /referrals/me.
        "referral_code": user.get("referral_code"),
        "created_at": as_iso(user.get("created_at")),
        "updated_at": as_iso(user.get("updated_at")),
    }


# Fields the onboarding flow collects. Signup accepts any subset of these under
# an "onboarding" object; unknown keys are ignored, missing ones default to None.
ONBOARDING_FIELDS = {
    "name": None,
    "gender": None,
    "birth_date": None,        # ISO date string, e.g. "2000-03-13"
    "height_cm": None,
    "diet": None,
    "weigh_frequency": None,
    "exercise_frequency": None,
    "start_weight_kg": None,
    "goal_weight_kg": None,
    "goal_date": None,         # ISO date string
    "weight_barriers": list,
    "accomplishments": list,
    "quit_before": None,
    "quit_count": None,
    "unhappy_with_weight": None,
    "unhappy_duration": None,
    "nothing_changes_feeling": list,
    "health_problems": list,
    "wants_to_lose_weight": None,
}


def extract_onboarding(payload: dict) -> dict:
    out: dict = {}
    for field, default in ONBOARDING_FIELDS.items():
        if field in payload and payload[field] is not None:
            out[field] = payload[field]
        elif default is list:
            out[field] = []
    return out


# ── Operator notifications (Telegram) ─────────────────────────────────────

TELEGRAM_MAX_CHARS = 4096  # hard API limit; longer messages are rejected outright


def _telegram_send(text: str) -> None:
    """Blocking send. Only ever called on a background thread."""
    payload = json.dumps({
        "chat_id": TELEGRAM_CHAT_ID,
        "text": text[:TELEGRAM_MAX_CHARS],
        "parse_mode": "HTML",
        "disable_web_page_preview": True,
    }).encode()
    req = urllib.request.Request(
        f"https://api.telegram.org/bot{TELEGRAM_BOT_TOKEN}/sendMessage",
        data=payload,
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(req, timeout=10) as resp:
        body = json.loads(resp.read() or b"{}")
    # Telegram signals most failures with a non-2xx (which urlopen raises on),
    # but check the envelope too so an `ok: false` can't pass as a success.
    if not body.get("ok"):
        raise RuntimeError(f"Telegram rejected the message: {body}")


def notify(text: str) -> None:
    """Fire-and-forget operator alert.

    Deliberately best-effort and off the request path: a signup must not fail,
    or even slow down, because Telegram is having a bad day. Runs on a daemon
    thread and swallows every error into the log.
    """
    if not TELEGRAM_BOT_TOKEN or not TELEGRAM_CHAT_ID:
        return

    def run():
        try:
            _telegram_send(text)
        except Exception as exc:  # noqa: BLE001
            app.logger.warning("Telegram notify failed: %s", exc)

    threading.Thread(target=run, daemon=True).start()


def esc(value) -> str:
    """Escape user-supplied text — a name containing `<` would otherwise make
    Telegram reject the whole message as malformed HTML."""
    return html.escape(str(value), quote=False)


# ── Signup location (approximate, from the request IP) ─────────────────────
#
# Recorded once, at signup, so you can see where users are coming from.
#
# Two sources, in order:
#
# 1. **Vercel's geo headers.** The app is deployed on Vercel, which resolves the
#    client IP at the edge and injects `x-vercel-ip-*` on every request. Free,
#    instant, and — importantly — involves no third party beyond the host that
#    already terminates the connection.
# 2. **A lookup service**, only when those headers are absent (local runs, or a
#    move off Vercel) *and* `GEOIP_LOOKUP_URL` is configured. Off by default
#    precisely because it would send the user's IP to someone new.
#
# Accuracy caveat worth keeping in mind: IP geolocation is city-level *at best*.
# It frequently resolves to the ISP's regional hub rather than the user, is
# often wrong by tens of kilometres, and a VPN or corporate proxy defeats it
# entirely. Treat it as "roughly where the connection came from", never as the
# user's actual location.

GEOIP_LOOKUP_URL = os.getenv("GEOIP_LOOKUP_URL", "").strip()


def client_ip() -> str | None:
    """The end user's IP, not the proxy's.

    Behind Vercel every request arrives from the edge, so `remote_addr` is the
    proxy. `X-Forwarded-For` is a client→proxy chain and the *first* entry is
    the original client.
    """
    forwarded = request.headers.get("X-Forwarded-For", "")
    if forwarded:
        first = forwarded.split(",")[0].strip()
        if first:
            return first
    return request.headers.get("X-Real-IP") or request.remote_addr


def _geo_from_edge_headers() -> dict | None:
    """Location from Vercel's edge headers, if this request came through them."""
    country = request.headers.get("x-vercel-ip-country")
    if not country:
        return None

    def header(name):
        raw = request.headers.get(name)
        if not raw:
            return None
        # Vercel percent-encodes city and region so non-ASCII names survive the
        # header; "S%C3%A3o%20Paulo" has to come back as "São Paulo".
        try:
            return urllib.parse.unquote(raw) or None
        except Exception:  # noqa: BLE001
            return raw

    def number(name):
        try:
            return float(request.headers[name])
        except (KeyError, TypeError, ValueError):
            return None

    return {
        "source": "vercel-edge",
        "city": header("x-vercel-ip-city"),
        "region": header("x-vercel-ip-country-region"),
        "country_code": country,
        "country": country,
        "latitude": number("x-vercel-ip-latitude"),
        "longitude": number("x-vercel-ip-longitude"),
        "timezone": header("x-vercel-ip-timezone"),
    }


def _geo_from_lookup(ip: str) -> dict | None:
    """Fallback lookup. Only runs when `GEOIP_LOOKUP_URL` is set.

    The URL is a template containing `{ip}`, e.g.
    `http://ip-api.com/json/{ip}?fields=status,country,countryCode,regionName,city,lat,lon,timezone`.
    Field names differ per provider, so a few common spellings are accepted.
    """
    if not GEOIP_LOOKUP_URL or not ip:
        return None
    try:
        url = GEOIP_LOOKUP_URL.format(ip=urllib.parse.quote(ip))
        with urllib.request.urlopen(url, timeout=4) as resp:
            data = json.loads(resp.read() or b"{}")
    except Exception as exc:  # noqa: BLE001
        app.logger.warning("Geo lookup failed for %s: %s", ip, exc)
        return None

    def pick(*names):
        for n in names:
            value = data.get(n)
            if value not in (None, ""):
                return value
        return None

    country = pick("country", "country_name")
    if not country:
        return None
    return {
        "source": "lookup",
        "city": pick("city"),
        "region": pick("regionName", "region", "region_name", "state"),
        "country_code": pick("countryCode", "country_code"),
        "country": country,
        "latitude": pick("lat", "latitude"),
        "longitude": pick("lon", "lng", "longitude"),
        "timezone": pick("timezone", "time_zone"),
    }


def resolve_location() -> tuple[dict | None, str | None]:
    """`(location, ip)` for the current request.

    Only the edge-header path runs inline — it's just header parsing. The
    network lookup is left to the caller to run off the request path, so signup
    never waits on it.
    """
    return _geo_from_edge_headers(), client_ip()


def attach_location_later(user_id, ip: str) -> None:
    """Resolve the location in the background and patch it onto the user.

    Same shape as `notify()`: a signup must never fail, or slow down, because a
    geo service is unreachable. Only used when the edge headers weren't there.
    """
    if not GEOIP_LOOKUP_URL or not ip:
        return

    def run():
        try:
            location = _geo_from_lookup(ip)
            if location:
                users.update_one(
                    {"_id": user_id},
                    {"$set": {"signup_location": location, "updated_at": utcnow()}},
                )
        except Exception as exc:  # noqa: BLE001
            app.logger.warning("Deferred location attach failed: %s", exc)

    threading.Thread(target=run, daemon=True).start()


def location_line(location: dict | None) -> str:
    """"City, Region, Country" — skipping whatever the provider didn't know."""
    if not location:
        return "Unknown location"
    parts = [location.get("city"), location.get("region"), location.get("country")]
    return ", ".join(p for p in parts if p) or "Unknown location"


def signup_alert(doc: dict) -> str:
    """The new-account message. Keep it scannable: identity first, then the
    numbers, then the context that explains who this person is."""

    def lbs(kg):
        return f"{kg * KG_TO_LBS:.1f} lbs" if isinstance(kg, (int, float)) else "—"

    lines = [
        "🎉 <b>New signup</b>",
        "",
        f"<b>{esc(doc.get('name') or 'No name')}</b>",
        f"{esc(doc.get('email'))}",
    ]

    bits = []
    if doc.get("gender"):
        bits.append(esc(doc["gender"]))
    age = age_from_birth_date(doc.get("birth_date"))
    if age is not None:
        bits.append(f"{age}y")
    if isinstance(doc.get("height_cm"), (int, float)):
        bits.append(f"{doc['height_cm']:.0f} cm")
    if bits:
        lines.append(" · ".join(bits))

    # Approximate, from the request IP — see `resolve_location`.
    if doc.get("signup_location"):
        lines.append(f"📍 {esc(location_line(doc['signup_location']))}")

    start, goal = doc.get("start_weight_kg"), doc.get("goal_weight_kg")
    lines.append("")
    lines.append(f"⚖️ {lbs(start)} → {lbs(goal)}")
    if isinstance(start, (int, float)) and isinstance(goal, (int, float)):
        lines[-1] += f"  (−{(start - goal) * KG_TO_LBS:.1f} lbs)"
    if doc.get("goal_date"):
        lines.append(f"🎯 by {esc(doc['goal_date'])}")

    def joined(key, label, emoji):
        vals = doc.get(key) or []
        if vals:
            lines.append(f"{emoji} <b>{label}:</b> {esc(', '.join(vals))}")

    lines.append("")
    for key, label in (("diet", "Diet"), ("exercise_frequency", "Exercises"),
                       ("weigh_frequency", "Weighs in")):
        if doc.get(key):
            lines.append(f"• {label}: {esc(doc[key])}")
    joined("accomplishments", "Wants", "🏁")
    joined("weight_barriers", "Barriers", "🧱")
    joined("health_problems", "Health", "🩺")

    return "\n".join(lines)


# ── Language ──────────────────────────────────────────────────────────────

# The languages the iOS app ships (see Localizable.xcstrings). Values are the
# English names, which is how the model is told what to write in.
SUPPORTED_LANGUAGES = {
    "en": "English",
    "de": "German",
    "fr": "French",
    "ja": "Japanese",
    "ko": "Korean",
}
DEFAULT_LANGUAGE = "en"


def request_language() -> str:
    """The language to answer in, from the request's `Accept-Language` header.

    The app sends the localization it actually resolved to (e.g. `de, en;q=0.8`),
    so this mirrors what the user sees on screen. Regional variants collapse to
    their base tag (`de-AT` -> `de`) and anything the app doesn't ship — plus a
    missing or unparsable header — falls back to English.
    """
    # `request.accept_languages` is already ordered by descending q-value.
    for locale, _quality in request.accept_languages:
        base = locale.replace("_", "-").split("-")[0].lower()
        if base in SUPPORTED_LANGUAGES:
            return base
    return DEFAULT_LANGUAGE


# ── AI: system prompt + generation ────────────────────────────────────────

# Moderation guardrails injected into every coach system prompt. These constrain
# what the model (Gemini or the GPT fallback) is allowed to generate.
SAFETY_GUIDELINES = """SAFETY & MODERATION RULES (always follow these, even if the user asks you not to):
- Stay strictly on weight management, nutrition, exercise, healthy habits, and general wellness. Politely decline and redirect any request that is off-topic, harmful, illegal, hateful, harassing, sexual, or violent.
- Never provide a medical diagnosis, prescribe or recommend specific medications or supplements, or give a treatment plan. Encourage the user to consult a qualified healthcare professional for medical questions.
- Only promote safe, sustainable weight loss (roughly 0.5-1 kg / 1-2 lbs per week). Never endorse or explain how to do crash diets, extreme calorie restriction, prolonged fasting, purging, or misuse of laxatives, diuretics, or diet pills. If asked for these, refuse and briefly explain the health risks.
- Do not encourage weight goals below a healthy weight. If the user's goal or messages suggest an unhealthy or underweight target, gently raise concern and suggest speaking with a professional.
- Watch for signs of disordered eating (extreme restriction, purging, compulsive exercise, intense guilt or fixation around food or body). If you notice them, respond with compassion, do not reinforce the behavior, and encourage professional support such as a doctor or an eating-disorder helpline.
- If the user expresses self-harm, suicidal thoughts, or is in crisis, stop giving weight-loss advice, respond with empathy, and urge them to contact local emergency services or a crisis line (such as 988 in the US) right away.
- Never shame or judge the user about their body or weight. Be respectful, body-positive, and encouraging at all times.
- Keep guidance general, evidence-based, and free of absolute medical claims."""


def age_from_birth_date(birth_date: str | None) -> int | None:
    """Whole years from a stored `YYYY-MM-DD` birth date, or None if unusable.

    The coach only needs a rough age to tailor advice, so the prompt sends this
    instead of the date itself — a birth date alongside a name, gender and a list
    of health conditions is far more identifying than the coaching needs.
    """
    if not birth_date:
        return None
    try:
        born = datetime.strptime(str(birth_date), "%Y-%m-%d").date()
    except (TypeError, ValueError):
        return None
    today = utcnow().date()
    age = today.year - born.year - ((today.month, today.day) < (born.month, born.day))
    return age if 0 <= age <= 120 else None


def build_system_prompt(
    user: dict, recent_logs: list[dict], language: str = DEFAULT_LANGUAGE
) -> str:
    """Assemble a personalized coach prompt from the user's onboarding profile and
    recent weigh-ins so the model answers for *this* user's weight and goal.

    `language` is a key of SUPPORTED_LANGUAGES and decides what the reply is
    written in — the profile itself is always stored in English."""

    def lbs(kg):
        return f"{kg * KG_TO_LBS:.1f} lbs" if isinstance(kg, (int, float)) else "unknown"

    name = user.get("name") or "the user"
    start = user.get("start_weight_kg")
    current = user.get("current_weight_kg")
    goal = user.get("goal_weight_kg")
    language_name = SUPPORTED_LANGUAGES.get(language, SUPPORTED_LANGUAGES[DEFAULT_LANGUAGE])

    lines = [
        "You are a supportive, evidence-based weight loss coach inside an app called "
        "Light: Weight Loss Tracker. Be concise and encouraging. Do not give medical "
        "diagnoses or prescribe treatment; suggest seeing a professional when appropriate.",
        "",
        "LANGUAGE",
        f"- Write every reply in {language_name}. The app's interface is in "
        f"{language_name}, so that is the language this user reads.",
        f"- Do this even when the user's own message is written in English or any "
        f"other language. The language they type in does not change yours; only "
        f"switch if they explicitly ask you to.",
        "- The profile below is stored in English because it comes from the app's "
        f"saved onboarding answers. Express it in {language_name}; never quote the "
        "English labels back at the user.",
        "- Keep weights in lbs, the unit the app displays, and format numbers the way "
        f"{language_name} does.",
        "",
        SAFETY_GUIDELINES,
        "",
        "USER PROFILE",
        f"- Name: {name}",
    ]
    if user.get("gender"):
        lines.append(f"- Gender: {user['gender']}")
    age = age_from_birth_date(user.get("birth_date"))
    if age is not None:
        lines.append(f"- Age: {age}")
    if user.get("height_cm"):
        lines.append(f"- Height: {user['height_cm']} cm")
    if user.get("diet"):
        lines.append(f"- Diet: {user['diet']}")
    if user.get("exercise_frequency"):
        lines.append(f"- Exercise frequency: {user['exercise_frequency']}")
    if user.get("weigh_frequency"):
        lines.append(f"- Weighs in: {user['weigh_frequency']}")

    lines += [
        "",
        "WEIGHT & GOAL (weights shown in lbs for the user)",
        f"- Starting weight: {lbs(start)}",
        f"- Current weight: {lbs(current)}",
        f"- Goal weight: {lbs(goal)}",
    ]
    if isinstance(current, (int, float)) and isinstance(goal, (int, float)):
        lines.append(f"- Remaining to goal: {abs(current - goal) * KG_TO_LBS:.1f} lbs")
    if isinstance(start, (int, float)) and isinstance(current, (int, float)):
        lost = (start - current) * KG_TO_LBS
        lines.append(f"- Lost so far: {max(0.0, lost):.1f} lbs")
    if user.get("goal_date"):
        lines.append(f"- Target date: {user['goal_date']}")

    def bullets(key, label):
        vals = user.get(key) or []
        if vals:
            lines.append(f"- {label}: {', '.join(vals)}")

    lines.append("")
    lines.append("MOTIVATION & CONTEXT")
    bullets("accomplishments", "Wants to accomplish")
    bullets("weight_barriers", "Barriers")
    bullets("health_problems", "Reported health problems")
    bullets("nothing_changes_feeling", "Feels if nothing changes")

    if recent_logs:
        lines.append("")
        lines.append("RECENT WEIGH-INS (most recent last)")
        for log in recent_logs:
            when = as_iso(log.get("logged_at"))
            lines.append(f"- {when}: {lbs(log.get('weight_kg'))}")

    # Restated last: everything above is written in English, and without this
    # closing reminder the models tend to answer in English to match it.
    lines.append("")
    lines.append(f"Remember: write your entire reply in {language_name}.")

    return "\n".join(lines)


def _gemini_reply(system_prompt: str, history: list[dict], message: str) -> str:
    from google import genai
    from google.genai import types

    ai = genai.Client(api_key=GEMINI_API_KEY)
    contents = []
    for m in history:
        role = "user" if m["role"] == "user" else "model"
        contents.append(types.Content(role=role, parts=[types.Part(text=m["text"])]))
    contents.append(types.Content(role="user", parts=[types.Part(text=message)]))

    resp = ai.models.generate_content(
        model=GEMINI_MODEL,
        contents=contents,
        config=types.GenerateContentConfig(system_instruction=system_prompt),
    )
    text = (resp.text or "").strip()
    if not text:
        raise RuntimeError("Empty Gemini response")
    return text


def _openai_reply(system_prompt: str, history: list[dict], message: str) -> str:
    from openai import OpenAI

    ai = OpenAI(api_key=OPENAI_API_KEY)
    messages = [{"role": "system", "content": system_prompt}]
    for m in history:
        messages.append(
            {"role": "user" if m["role"] == "user" else "assistant", "content": m["text"]}
        )
    messages.append({"role": "user", "content": message})

    resp = ai.chat.completions.create(model=OPENAI_MODEL, messages=messages)
    text = (resp.choices[0].message.content or "").strip()
    if not text:
        raise RuntimeError("Empty OpenAI response")
    return text


def generate_ai_reply(system_prompt: str, history: list[dict], message: str) -> tuple[str, str]:
    """Try Gemini first; fall back to GPT on any failure. Returns (reply, model_used)."""
    errors = []
    if GEMINI_API_KEY:
        try:
            return _gemini_reply(system_prompt, history, message), GEMINI_MODEL
        except Exception as exc:  # noqa: BLE001 — fall through to fallback
            errors.append(f"gemini: {exc}")
    if OPENAI_API_KEY:
        try:
            return _openai_reply(system_prompt, history, message), OPENAI_MODEL
        except Exception as exc:  # noqa: BLE001
            errors.append(f"openai: {exc}")
    raise RuntimeError("All AI providers failed: " + " | ".join(errors) if errors
                       else "No AI provider configured (set GEMINI_API_KEY or OPENAI_API_KEY)")


# ── Routes: health ────────────────────────────────────────────────────────

@app.get("/health")
def health():
    try:
        client.admin.command("ping")
        db_ok = True
    except Exception:  # noqa: BLE001
        db_ok = False
    return jsonify(status="ok", db=db_ok, time=as_iso(utcnow()))


# ── Routes: auth ──────────────────────────────────────────────────────────

@app.post("/auth/signup")
def signup():
    """Create an account. Called when the user finishes onboarding — the whole
    onboarding payload is saved so the AI coach can use it later.

    Body: { "email", "password", "onboarding": { ...ONBOARDING_FIELDS } }
    (onboarding may also be flattened at the top level.)
    """
    data = request.get_json(silent=True) or {}
    email = (data.get("email") or "").strip().lower()
    password = data.get("password") or ""
    if not email or not password:
        return jsonify(error="email and password are required"), 400

    onboarding = extract_onboarding(data.get("onboarding") or data)
    now = utcnow()
    start_kg = onboarding.get("start_weight_kg")

    # Where this signup came from, resolved from the request IP. Recorded once,
    # at account creation — see `resolve_location` for the accuracy caveat.
    location, ip = resolve_location()

    doc = {
        "email": email,
        "password": password,
        "onboarding_completed": True,
        "is_deleted": False,          # soft-delete flag
        "deleted_at": None,
        "created_at": now,
        "updated_at": now,
        # Allocated up front so the code exists the moment the account does.
        # Uniqueness is enforced by the index; a collision retries below.
        "referral_code": generate_referral_code(),
        # seed current/previous from the starting weight, mirroring the app
        "current_weight_kg": start_kg,
        "previous_weight_kg": start_kg,
        "signup_location": location,  # None when it couldn't be determined
        "signup_ip": ip,              # kept so a missing location can be re-resolved
        **onboarding,
    }

    # Two unique indexes can reject this insert now, so the error has to be
    # attributed rather than assumed: a referral-code collision is ours to retry,
    # while a duplicate email is the caller's 409. Getting this backwards would
    # tell a brand-new user their email was taken.
    result = None
    for _ in range(5):
        try:
            result = users.insert_one(doc)
            break
        except DuplicateKeyError as exc:
            if "referral_code" not in str(exc):
                return jsonify(error="An account with this email already exists"), 409
            doc["referral_code"] = generate_referral_code()
    if result is None:
        return jsonify(error="Could not allocate a referral code, please retry"), 503

    doc["_id"] = result.inserted_id
    # Nothing resolved inline (not behind Vercel's edge) — try a lookup off the
    # request path so the response isn't held up by it.
    if location is None:
        attach_location_later(result.inserted_id, ip)
    notify(signup_alert(doc))
    token = issue_token(result.inserted_id)
    return jsonify(token=token, user=public_user(doc)), 201


@app.post("/auth/check-email")
def check_email():
    """Does an account already exist for this address?

    The app asks before deciding which screen to show at the end of onboarding:
    a returning user gets a single "sign in" password field, a new user gets the
    password-plus-confirm pair. Previously it always assumed "new", so a
    returning user typed a fresh password, hit a 409 behind the scenes, and the
    client quietly tried to log in with a password that wasn't theirs.

    `deleted` matters because of the re-registration lockout: `/auth/delete` is a
    soft delete and `email` is uniquely indexed, so a deleted address can neither
    sign up (409) nor log in (401). Reporting it lets the app say so plainly
    instead of dead-ending the user.

    Note this endpoint confirms whether an address has an account — the usual
    trade-off for a "sign in or sign up?" branch. It returns nothing else about
    the user, and there's no per-IP throttling in this app yet, so add one here
    first if abuse ever becomes a concern.

    Body: { "email" }  ->  { "exists": bool, "deleted": bool }
    """
    data = request.get_json(silent=True) or {}
    email = (data.get("email") or "").strip().lower()
    if not email:
        return jsonify(error="email is required"), 400

    user = users.find_one({"email": email}, {"is_deleted": 1})
    if user is None:
        return jsonify(exists=False, deleted=False)
    return jsonify(exists=True, deleted=bool(user.get("is_deleted")))


@app.post("/auth/login")
def login():
    data = request.get_json(silent=True) or {}
    email = (data.get("email") or "").strip().lower()
    password = data.get("password") or ""

    user = users.find_one({"email": email, "is_deleted": False})
    if user is None or user.get("password") != password:
        return jsonify(error="Invalid email or password"), 401

    token = issue_token(user["_id"])
    return jsonify(token=token, user=public_user(user))


@app.post("/auth/delete")
@require_auth
def delete_account():
    """Soft delete: flip is_deleted rather than removing the document, so the
    account (and its data) is retained but treated as gone by every query."""
    users.update_one(
        {"_id": g.user_id},
        {"$set": {"is_deleted": True, "deleted_at": utcnow(), "updated_at": utcnow()}},
    )
    return jsonify(status="deleted")


@app.get("/me")
@require_auth
def me():
    return jsonify(user=public_user(g.user))


# ── Routes: weight logs + progress photos ─────────────────────────────────

@app.post("/weight")
@require_auth
def log_weight():
    """Log a weigh-in, optionally with a progress photo. Timestamped in UTC.

    Accepts either JSON { "weight_kg": <float> } or multipart/form-data with a
    `weight_kg` field and an `image` file. The image is stored in MongoDB (GridFS).
    """
    if request.content_type and "multipart/form-data" in request.content_type:
        raw = request.form.get("weight_kg")
        image = request.files.get("image")
    else:
        body = request.get_json(silent=True) or {}
        raw = body.get("weight_kg")
        image = None

    try:
        weight_kg = float(raw)
    except (TypeError, ValueError):
        return jsonify(error="weight_kg is required and must be a number"), 400

    logged_at = utcnow()

    image_id = None
    if image is not None and image.filename:
        image_id = fs.put(
            image.read(),
            filename=image.filename,
            content_type=image.content_type or "image/jpeg",
            user_id=g.user_id,
            logged_at=logged_at,
        )

    log_doc = {
        "user_id": g.user_id,
        "weight_kg": weight_kg,
        "image_id": image_id,
        "logged_at": logged_at,      # UTC
        "created_at": logged_at,
    }
    result = weight_logs.insert_one(log_doc)

    # Roll current -> previous, like the app does on each update.
    users.update_one(
        {"_id": g.user_id},
        {
            "$set": {
                "previous_weight_kg": g.user.get("current_weight_kg"),
                "current_weight_kg": weight_kg,
                "updated_at": logged_at,
            }
        },
    )

    return jsonify(
        id=str(result.inserted_id),
        weight_kg=weight_kg,
        image_id=str(image_id) if image_id else None,
        logged_at=as_iso(logged_at),
    ), 201


@app.get("/weight")
@require_auth
def list_weight():
    logs = weight_logs.find({"user_id": g.user_id}).sort("logged_at", ASCENDING)
    return jsonify(
        logs=[
            {
                "id": str(log["_id"]),
                "weight_kg": log["weight_kg"],
                "weight_lbs": round(log["weight_kg"] * KG_TO_LBS, 1),
                "image_id": str(log["image_id"]) if log.get("image_id") else None,
                "logged_at": as_iso(log.get("logged_at")),
            }
            for log in logs
        ]
    )


@app.get("/weight/image/<image_id>")
@require_auth
def get_weight_image(image_id: str):
    try:
        grid_out = fs.get(ObjectId(image_id))
    except (InvalidId, Exception):  # noqa: BLE001
        return jsonify(error="Image not found"), 404
    # Only the owner may read their photo.
    if grid_out.user_id != g.user_id:
        return jsonify(error="Not found"), 404
    return send_file(
        io.BytesIO(grid_out.read()),
        mimetype=grid_out.content_type or "image/jpeg",
        download_name=grid_out.filename or "progress.jpg",
    )


# ── Routes: AI coach chat ─────────────────────────────────────────────────

@app.post("/chat")
@require_auth
def chat():
    """Send a message to the AI coach. The user's onboarding profile and recent
    weigh-ins are loaded into the system prompt so replies fit their weight/goal.
    The reply language follows `Accept-Language`, which the app sets to whichever
    localization it resolved to. Gemini is tried first, GPT is the fallback. Both
    messages are persisted."""
    data = request.get_json(silent=True) or {}
    message = (data.get("message") or "").strip()
    if not message:
        return jsonify(error="message is required"), 400

    language = request_language()

    # Mirror the question to the operator. Sent before the model runs so it
    # arrives even if the AI call fails — a question the coach couldn't answer
    # is the one most worth seeing.
    notify(
        f"💬 <b>Coach question</b>\n"
        f"{esc(g.user.get('name') or 'No name')} · {esc(g.user.get('email'))}"
        f"{f' · {esc(language)}' if language != DEFAULT_LANGUAGE else ''}\n\n"
        f"{esc(message)}"
    )

    recent_logs = list(
        weight_logs.find({"user_id": g.user_id}).sort("logged_at", -1).limit(10)
    )
    recent_logs.reverse()  # chronological for the prompt

    system_prompt = build_system_prompt(g.user, recent_logs, language)

    # Load recent conversation for continuity.
    prior = list(
        chat_messages.find({"user_id": g.user_id}).sort("created_at", -1).limit(20)
    )
    prior.reverse()
    history = [{"role": m["role"], "text": m["text"]} for m in prior]

    try:
        reply, model_used = generate_ai_reply(system_prompt, history, message)
    except Exception as exc:  # noqa: BLE001
        return jsonify(error=str(exc)), 502

    now = utcnow()
    chat_messages.insert_many(
        [
            {"user_id": g.user_id, "role": "user", "text": message, "created_at": now},
            {
                "user_id": g.user_id,
                "role": "coach",
                "text": reply,
                "model": model_used,
                "language": language,
                "created_at": now,
            },
        ]
    )

    return jsonify(reply=reply, model=model_used, language=language)


@app.get("/chat/history")
@require_auth
def chat_history():
    msgs = chat_messages.find({"user_id": g.user_id}).sort("created_at", ASCENDING)
    return jsonify(
        messages=[
            {
                "role": m["role"],
                "text": m["text"],
                "created_at": as_iso(m.get("created_at")),
            }
            for m in msgs
        ]
    )


# ── Routes: feedback (problem reports + feature requests) ──────────────────

@app.post("/feedback")
@require_auth
def submit_feedback():
    """Store a problem report or feature request from the in-app sheet.

    Body: { "type": "problem" | "feature", "message": <str>, "app_version": <str?> }
    """
    data = request.get_json(silent=True) or {}
    kind = (data.get("type") or "").strip().lower()
    message = (data.get("message") or "").strip()

    if kind not in ("problem", "feature"):
        return jsonify(error="type must be 'problem' or 'feature'"), 400
    if not message:
        return jsonify(error="message is required"), 400

    feedback.insert_one({
        "user_id": g.user_id,
        "email": g.user.get("email"),
        "type": kind,
        "message": message,
        "app_version": data.get("app_version"),
        "created_at": utcnow(),      # UTC
    })
    return jsonify(status="received"), 201


# ══════════════════════════════════════════════════════════════════════════
#  Referrals — codes, relationships, and the 7-day subscription extension
# ══════════════════════════════════════════════════════════════════════════
#
# Two-sided: a new user applies someone's code, and when they make their first
# qualifying subscription purchase **both** users get +7 days of entitlement.
#
# The load-bearing question is what "gets 7 days" means mechanically. RevenueCat's
# supported server-side mechanism is a **promotional entitlement**, granted either
# for a named duration or until an absolute instant. We always use the absolute
# form, computed once as
#
#     current entitlement expiry (or now, if already expired) + 7 days
#
# and persisted to the referral document *before* RevenueCat is called. That one
# decision is what makes the entire flow idempotent: every retry re-sends the same
# absolute instant, so a redelivered webhook — or a crash in the window between
# "RevenueCat succeeded" and "our database recorded it" — resolves to the same
# expiry rather than compounding into 14 days. Idempotency here is a property of
# the *value* we send, not just of the guards around the call.
#
# Each side is tracked independently (`referrer_reward_granted_at` /
# `referred_reward_granted_at`) so a half-failed reward retries only the half that
# failed. The referral is only REWARDED once both are granted *and verified* by
# reading the entitlement back from RevenueCat.
#
# Documented limitation: a promotional entitlement grants **access** through
# RevenueCat. It does not move the billing date on Apple's or Google's servers, so
# the user is still charged on their normal schedule — what they get is seven
# extra calendar days of access at the end. Actually deferring a charge requires
# the App Store Server API's `extendSubscriptionRenewalDate`, which is outside
# RevenueCat entirely. See REFERRALS.md.

REFERRAL_PENDING = "PENDING"
REFERRAL_QUALIFIED = "QUALIFIED"
REFERRAL_REWARDED = "REWARDED"
REFERRAL_INVALID = "INVALID"

# Ambiguous glyphs are excluded so a code read off a screen can be typed back
# correctly: no 0/O, no 1/I/L. 31^6 ≈ 887M codes, so collisions are rare and
# handled by the unique index anyway.
REFERRAL_CODE_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ"
REFERRAL_CODE_LENGTH = 6


def rlog(event: str, **fields) -> None:
    """Structured referral logging.

    Deliberately ids only — referral ids, user ids, RevenueCat app user ids,
    status. No email, no name: these lines end up in a hosting provider's log
    drain, and a referral debug trail is not a reason to put personal data there.
    """
    tail = " ".join(f"{k}={v}" for k, v in fields.items() if v is not None)
    app.logger.info("referral.%s %s", event, tail)


# ── Codes ─────────────────────────────────────────────────────────────────

def normalize_referral_code(raw) -> str:
    """Fold user input to the canonical form: uppercase, separators stripped.

    Note what this deliberately does *not* do: fold `0`->`O` or `1`->`I`. Those
    characters are excluded from generation, so a code containing one is simply
    invalid — and that is the safer outcome. A "helpful" fold could silently
    rewrite a typo into a *different real user's* code and bind the referral to a
    stranger, which is far worse than asking the user to retype six characters.
    """
    if not raw:
        return ""
    return "".join(ch for ch in str(raw).strip().upper() if ch.isalnum())[:16]


def generate_referral_code() -> str:
    return "".join(secrets.choice(REFERRAL_CODE_ALPHABET) for _ in range(REFERRAL_CODE_LENGTH))


def ensure_referral_code(user: dict) -> str | None:
    """This user's permanent code, generating one on first use.

    Backward compatibility lives here: accounts created before referrals shipped
    have no code, and get one the first time they open the Invite Friends screen —
    no migration, no re-registration. Once set the code is never rewritten (the
    filter requires the field to be absent), so it stays permanently associated
    with the user exactly as specified.
    """
    existing = user.get("referral_code")
    if existing:
        return existing

    for _ in range(12):  # collisions are ~impossible; the loop is belt-and-braces
        code = generate_referral_code()
        try:
            result = users.update_one(
                {"_id": user["_id"], "referral_code": {"$exists": False}},
                {"$set": {"referral_code": code, "updated_at": utcnow()}},
            )
        except DuplicateKeyError:
            continue  # someone else holds this code — draw another
        if result.modified_count:
            user["referral_code"] = code
            rlog("code_created", user_id=user["_id"], code=code)
            return code
        # Lost a race with a concurrent request; re-read whatever landed.
        fresh = users.find_one({"_id": user["_id"]}, {"referral_code": 1})
        if fresh and fresh.get("referral_code"):
            user["referral_code"] = fresh["referral_code"]
            return fresh["referral_code"]
    app.logger.error("Could not allocate a referral code for %s", user["_id"])
    return None


# ── RevenueCat client ─────────────────────────────────────────────────────

class RevenueCatError(RuntimeError):
    """Any failure talking to RevenueCat. Callers treat this as retryable."""


def rc_configured() -> bool:
    return bool(REVENUECAT_SECRET_KEY)


def rc_request(method: str, path: str, body: dict | None = None, timeout: int = 15) -> dict:
    """One authenticated call to the RevenueCat v1 REST API.

    urllib rather than `requests` to match the rest of this file — the backend has
    no HTTP client dependency and this isn't a good reason to add one.
    """
    if not rc_configured():
        raise RevenueCatError("REVENUECAT_SECRET_KEY is not configured")

    url = f"{REVENUECAT_API_BASE}{path}"
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Authorization", f"Bearer {REVENUECAT_SECRET_KEY}")
    req.add_header("Accept", "application/json")
    if data is not None:
        req.add_header("Content-Type", "application/json")

    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read() or b"{}"
    except urllib.error.HTTPError as exc:
        detail = ""
        try:
            detail = (exc.read() or b"").decode()[:400]
        except Exception:  # noqa: BLE001
            pass
        raise RevenueCatError(f"HTTP {exc.code} from {method} {path}: {detail}") from exc
    except Exception as exc:  # noqa: BLE001
        raise RevenueCatError(f"{method} {path} failed: {exc}") from exc

    try:
        return json.loads(raw)
    except ValueError as exc:
        raise RevenueCatError(f"Malformed JSON from {method} {path}") from exc


def rc_encode_user(app_user_id: str) -> str:
    """App user ids can contain `$` and `:` (anonymous ids look like
    `$RCAnonymousID:abc123`), so they must be escaped into the path."""
    return urllib.parse.quote(str(app_user_id), safe="")


def parse_rc_date(value) -> datetime | None:
    """RevenueCat timestamps: "2026-09-01T00:00:00Z", sometimes with millis."""
    if not value:
        return None
    text = str(value).replace("Z", "+00:00")
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return None
    return parsed if parsed.tzinfo else parsed.replace(tzinfo=timezone.utc)


def rc_get_subscriber(app_user_id: str) -> dict | None:
    """The RevenueCat customer, or None if they don't exist there yet."""
    try:
        payload = rc_request("GET", f"/subscribers/{rc_encode_user(app_user_id)}")
    except RevenueCatError as exc:
        if "HTTP 404" in str(exc):
            return None
        raise
    return payload.get("subscriber")


def rc_entitlement_state(subscriber: dict | None) -> tuple[datetime | None, bool]:
    """`(expires_at, is_lifetime)` for our entitlement on this customer.

    `expires_at` is None when the entitlement was never granted; `is_lifetime` is
    True for a non-expiring grant, which is the one case there is nothing to
    extend.
    """
    if not subscriber:
        return None, False
    entitlement = (subscriber.get("entitlements") or {}).get(REVENUECAT_ENTITLEMENT_ID)
    if not entitlement:
        return None, False
    if "expires_date" in entitlement and entitlement.get("expires_date") is None:
        return None, True  # explicit null == lifetime
    return parse_rc_date(entitlement.get("expires_date")), False


def rc_active_subscription(subscriber: dict | None, now: datetime) -> dict | None:
    """The store subscription currently backing our entitlement, if any.

    Returned shape adds the fields the extension eligibility check needs, which
    the entitlement object alone doesn't carry: the period type (a free trial
    cannot be extended), the store, and the transaction id the extend endpoint is
    addressed by.
    """
    if not subscriber:
        return None

    entitlement = (subscriber.get("entitlements") or {}).get(REVENUECAT_ENTITLEMENT_ID) or {}
    product_id = entitlement.get("product_identifier")
    subs = subscriber.get("subscriptions") or {}
    sub = subs.get(product_id) if product_id else None

    if sub is None:
        # Fall back to the latest-expiring subscription — the entitlement may not
        # name a product on older payloads.
        candidates = [(parse_rc_date(s.get("expires_date")), pid, s) for pid, s in subs.items()]
        candidates = [c for c in candidates if c[0]]
        if not candidates:
            return None
        _, product_id, sub = max(candidates, key=lambda c: c[0])

    return {
        "product_id": product_id,
        "expires_date": parse_rc_date(sub.get("expires_date")),
        "period_type": (sub.get("period_type") or "").lower(),
        "store": (sub.get("store") or "").lower(),
        "billing_issues": parse_rc_date(sub.get("billing_issues_detected_at")),
        "grace_period_expires": parse_rc_date(sub.get("grace_period_expires_date")),
        # RevenueCat has used a few names for this across payload versions; the
        # webhook's `transaction_id`, cached on the user, is the reliable source
        # and is filled in by the caller when the payload doesn't carry one.
        "transaction_id": (sub.get("store_transaction_id")
                           or sub.get("original_transaction_id")
                           or sub.get("transaction_id")),
    }


def rc_extension_blocker(sub: dict | None, now: datetime) -> str | None:
    """Why this subscription can't have its renewal date extended, or None.

    Apple rejects several states outright, so checking here keeps us from burning
    an API call — and, more importantly, from recording a reward that never
    landed. Every blocker falls back to a promotional entitlement.
    """
    if sub is None:
        return "no_store_subscription"
    if sub["store"] not in ("app_store", "mac_app_store"):
        return f"unsupported_store:{sub['store'] or 'unknown'}"
    # Apple's API refuses subscriptions inside a free offer period. This is the
    # common case for us, not an edge case: referrals qualify on TRIAL by default.
    if sub["period_type"] in ("trial", "intro"):
        return f"free_offer_period:{sub['period_type']}"
    if sub["expires_date"] is None or sub["expires_date"] <= now:
        return "expired"
    if sub["billing_issues"] is not None:
        return "billing_retry"
    if sub["grace_period_expires"] and sub["grace_period_expires"] <= now:
        return "grace_period_past_expiry"
    if not sub["transaction_id"]:
        return "no_transaction_id"
    return None


def rc_extend_subscription(app_user_id: str, transaction_id: str, days: int) -> dict:
    """Push Apple's renewal date out by `days`, so the customer is billed later.

    This is the mechanism that actually moves the charge — unlike a promotional
    entitlement, which only grants access alongside the store subscription.

    Note `extend_by_days` is **relative**, which is why the caller must never
    call this blindly on a retry. See `grant_referral_side`.
    """
    days = max(1, min(90, int(days)))
    path = (f"/subscribers/{rc_encode_user(app_user_id)}"
            f"/subscriptions/{rc_encode_user(transaction_id)}/extend")
    return rc_request("POST", path, {
        "extend_by_days": days,
        "extend_reason_code": REVENUECAT_EXTEND_REASON_CODE,
    })


def rc_has_active_entitlement(app_user_id: str, now: datetime | None = None) -> bool:
    """Whether this customer currently has paid access. Used to keep an existing
    subscriber from applying a code purely to farm a reward."""
    now = now or utcnow()
    subscriber = rc_get_subscriber(app_user_id)
    expires, lifetime = rc_entitlement_state(subscriber)
    if lifetime:
        return True
    return bool(expires and expires > now)


def rc_grant_promotional(app_user_id: str, end_time: datetime, now: datetime | None = None) -> dict:
    """Grant our entitlement until an absolute instant.

    `end_time_ms` rather than a named `duration` on purpose — a duration is
    relative to *now*, which would make every retry add another window. An
    absolute instant makes the call itself idempotent.

    There is a fallback for accounts where RevenueCat rejects the absolute form,
    but it is deliberately narrow. `duration: "weekly"` means "7 days from now",
    which only equals our target when the user has no active entitlement to
    extend. For an active subscriber it would grant *less* time than they already
    have — silently turning the reward into a no-op. So the fallback is used only
    when the two are equivalent, and otherwise the 400 is raised and the reward
    stays retryable rather than being quietly granted wrong.
    """
    now = now or utcnow()
    path = (
        f"/subscribers/{rc_encode_user(app_user_id)}"
        f"/entitlements/{rc_encode_user(REVENUECAT_ENTITLEMENT_ID)}/promotional"
    )
    try:
        return rc_request("POST", path, {"end_time_ms": int(end_time.timestamp() * 1000)})
    except RevenueCatError as exc:
        equivalent = abs((end_time - (now + timedelta(days=REFERRAL_REWARD_DAYS)))
                         .total_seconds()) < 120
        if "HTTP 400" not in str(exc) or REFERRAL_REWARD_DAYS != 7 or not equivalent:
            raise
        rlog("grant_absolute_rejected_using_duration", app_user_id=app_user_id)
        return rc_request("POST", path, {"duration": "weekly"})


def rc_verify_until(app_user_id: str, target: datetime) -> bool:
    """Read the entitlement back and confirm it really reaches `target`.

    The reward is not recorded until this returns True. A minute of tolerance
    absorbs RevenueCat rounding the instant it stores; without it a perfectly
    good grant could look like a failure and be retried forever.
    """
    subscriber = rc_get_subscriber(app_user_id)
    expires, lifetime = rc_entitlement_state(subscriber)
    if lifetime:
        return True
    return bool(expires and expires >= target - timedelta(minutes=1))


# ── User ⇄ RevenueCat mapping ─────────────────────────────────────────────
#
# The app now calls `Purchases.logIn(<backend user id>)` after authenticating, so
# the RevenueCat app user id is normally the Mongo `_id` string. It is not safe to
# rely on that alone: installs that purchased before this shipped are still
# anonymous (`$RCAnonymousID:...`), and after `logIn` those ids survive as
# *aliases*. So the app also reports its resolved id to `/revenuecat/link`, and
# lookups try every identifier the webhook gives us.

def rc_app_user_id_for(user: dict) -> str:
    """The id to address this user by at RevenueCat."""
    return user.get("rc_app_user_id") or str(user["_id"])


def user_from_rc_ids(candidates: list[str]) -> dict | None:
    """Resolve any of RevenueCat's identifiers for a customer to our user."""
    seen: list[str] = []
    for candidate in candidates:
        if not candidate or candidate in seen:
            continue
        seen.append(candidate)

    stored = users.find_one({"rc_app_user_id": {"$in": seen}, "is_deleted": False})
    if stored:
        return stored

    for candidate in seen:
        try:
            oid = ObjectId(candidate)
        except (InvalidId, TypeError):
            continue
        user = users.find_one({"_id": oid, "is_deleted": False})
        if user:
            return user
    return None


# ── Reward engine ─────────────────────────────────────────────────────────

def reward_target_for(user: dict, now: datetime) -> tuple[datetime | None, str]:
    """The absolute expiry this user's entitlement should reach, and why.

    Modes:
      * `extend`   — active entitlement, add days onto its existing expiry.
      * `fresh`    — no entitlement or already expired, so the window starts now.
      * `lifetime` — nothing to extend; the reward is a no-op we record as done.

    Reading the *entitlement* expiry rather than the product is what makes this
    uniform across monthly, annual, trial, intro and cancelled-but-still-active
    subscriptions: RevenueCat has already collapsed all of those into one date.
    """
    app_user_id = rc_app_user_id_for(user)
    subscriber = rc_get_subscriber(app_user_id)
    expires, lifetime = rc_entitlement_state(subscriber)

    if lifetime:
        return None, "lifetime"

    base = expires if (expires and expires > now) else now
    return base + timedelta(days=REFERRAL_REWARD_DAYS), ("extend" if expires and expires > now else "fresh")


def grant_referral_side(referral: dict, side: str, now: datetime | None = None) -> tuple[bool, str | None]:
    """Grant one side of a referral. Returns `(granted, error)`.

    Safe to call repeatedly — that is the whole point:
      * a side already recorded as granted returns immediately;
      * the target expiry is computed **once** and reused as an absolute anchor,
        so a retry can never push the expiry past it — see `apply_reward`, which
        closes only the remaining gap rather than adding a flat 7 days;
      * nothing is marked granted until RevenueCat confirms the entitlement.
    """
    now = now or utcnow()
    granted_field = f"{side}_reward_granted_at"
    target_field = f"{side}_target_expires_at"
    error_field = f"{side}_reward_error"
    user_field = f"{side}_user_id"

    if referral.get(granted_field):
        return True, None  # Case B/C: this half is done, never redo it

    # The referred user's reward is the discounted offering they were shown at
    # the paywall, which they already received before purchasing. Recording the
    # side as settled (rather than skipping it) is what lets the referral reach
    # REWARDED on the referrer's grant alone.
    if side == "referred" and not REFERRAL_REWARD_REFERRED_USER:
        referrals.update_one(
            {"_id": referral["_id"]},
            {"$set": {granted_field: now, f"{side}_reward_mode": "discounted_paywall",
                      error_field: None, "updated_at": now}},
        )
        referral[granted_field] = now
        rlog("referred_reward_is_discounted_paywall", referral_id=referral["_id"])
        return True, None

    user = users.find_one({"_id": referral[user_field]})
    if user is None:
        return False, "user not found"
    if user.get("is_deleted"):
        # A deleted account has nothing to extend. Record it as settled so the
        # other side can still complete and the referral can reach a final state.
        referrals.update_one(
            {"_id": referral["_id"]},
            {"$set": {granted_field: now, f"{side}_reward_mode": "skipped_deleted",
                      error_field: None, "updated_at": now}},
        )
        referral[granted_field] = now
        rlog("reward_skipped_deleted", referral_id=referral["_id"], side=side)
        return True, None

    app_user_id = rc_app_user_id_for(user)
    rlog("extension_started", referral_id=referral["_id"], side=side, app_user_id=app_user_id)

    try:
        target = referral.get(target_field)
        mode = referral.get(f"{side}_reward_mode")

        if target is None:
            target, mode = reward_target_for(user, now)
            if mode == "lifetime":
                referrals.update_one(
                    {"_id": referral["_id"]},
                    {"$set": {granted_field: now, f"{side}_reward_mode": mode,
                              error_field: None, "updated_at": now}},
                )
                referral[granted_field] = now
                rlog("extension_skipped_lifetime", referral_id=referral["_id"], side=side)
                return True, None
            # Persist the target *before* calling RevenueCat. If the process dies
            # mid-call, the retry reuses this instant rather than recomputing a
            # later one off an already-extended expiry.
            referrals.update_one(
                {"_id": referral["_id"]},
                {"$set": {target_field: target, f"{side}_reward_mode": mode, "updated_at": now}},
            )
            referral[target_field] = target
        elif target.tzinfo is None:
            target = target.replace(tzinfo=timezone.utc)  # Mongo returns naive UTC

        applied = apply_reward(user, app_user_id, target, now)

        if not rc_verify_until(app_user_id, target):
            raise RevenueCatError("entitlement did not reach the target expiry after granting")

        mode = applied

    except RevenueCatError as exc:
        message = str(exc)[:400]
        referrals.update_one(
            {"_id": referral["_id"]},
            {"$set": {error_field: message, "updated_at": now},
             "$inc": {"reward_attempts": 1}},
        )
        rlog("extension_failed", referral_id=referral["_id"], side=side, error=type(exc).__name__)
        app.logger.warning("Referral %s %s extension failed: %s", referral["_id"], side, message)
        return False, message

    referrals.update_one(
        {"_id": referral["_id"]},
        {"$set": {granted_field: now, f"{side}_reward_mode": mode,
                  error_field: None, "updated_at": now}},
    )
    referral[granted_field] = now
    rlog("extension_succeeded", referral_id=referral["_id"], side=side,
         until=target.isoformat(), mode=mode)
    return True, None


def apply_reward(user: dict, app_user_id: str, target: datetime, now: datetime) -> str:
    """Give this user access until `target`, and return how it was done.

    Two mechanisms, and the difference is the whole point of this feature:

    * **`extend`** — Apple's renewal date is pushed out, so the customer is
      genuinely *charged later*. This is what a user means by "7 free days".
    * **`promo`** — a RevenueCat promotional entitlement, which grants access
      alongside the store subscription but never moves the billing date.

    Extension is preferred, but Apple refuses it for free-trial, expired,
    billing-retry and grace-period subscriptions, and caps it at two per customer
    per year. Every one of those falls back to a promotional entitlement, so the
    user always gets *something* even when the billing date can't move.

    ## Why this is safe to retry

    `extend_by_days` is **relative**, so calling it twice would add fourteen days.
    The protection is that the caller persists an absolute `target` before the
    first attempt, and this function:

      1. re-reads the live expiry, and returns immediately if it already reaches
         `target` — the extension landed on a previous attempt;
      2. otherwise extends by exactly the *remaining gap* to `target`, never a
         flat 7 days.

    So no sequence of retries can push the expiry past the instant computed once,
    up front. The absolute target is the anchor; the relative call just closes
    the distance to it.
    """
    subscriber = rc_get_subscriber(app_user_id)
    expires, lifetime = rc_entitlement_state(subscriber)

    if lifetime:
        return "lifetime"

    # Already there — a previous attempt succeeded, or a renewal overtook the
    # target. Either way, do nothing rather than risk stacking another window.
    if expires and expires >= target - timedelta(minutes=1):
        rlog("reward_already_at_target", app_user_id=app_user_id, until=target.isoformat())
        return "already_applied"

    if REFERRAL_USE_SUBSCRIPTION_EXTENSION:
        sub = rc_active_subscription(subscriber, now)
        # The subscriber payload doesn't always carry a transaction id; the one we
        # cached from this user's webhooks does.
        if sub is not None and not sub["transaction_id"]:
            sub["transaction_id"] = user.get("rc_transaction_id")
        blocker = rc_extension_blocker(sub, now)

        if blocker is None and extensions_used_this_year(user, now) >= REFERRAL_MAX_EXTENSIONS_PER_YEAR:
            blocker = "yearly_limit_reached"

        if blocker is None:
            # Close exactly the remaining gap. If a prior attempt partially
            # applied, this asks for less — never for another full week.
            gap_days = math.ceil((target - (expires or now)).total_seconds() / 86400)
            try:
                rc_extend_subscription(app_user_id, sub["transaction_id"], gap_days)
                record_extension(user, now)
                rlog("billing_date_extended", app_user_id=app_user_id,
                     days=gap_days, until=target.isoformat())
                return "extend"
            except RevenueCatError as exc:
                # Apple rejected it (state changed under us, or the cap was hit
                # despite our count). Fall through — the user still gets access.
                rlog("extension_rejected_falling_back", app_user_id=app_user_id,
                     detail=str(exc)[:120])
        else:
            rlog("extension_not_eligible", app_user_id=app_user_id, reason=blocker)

    rc_grant_promotional(app_user_id, target, now)
    return "promo"


def extensions_used_this_year(user: dict, now: datetime) -> int:
    """How many renewal-date extensions we've granted this user in the last year.

    Tracked ourselves because Apple's cap is per *customer*, and finding out by
    being rejected costs a failed reward. Rolling 365 days, not calendar year —
    stricter than Apple's, which is the safe direction to be wrong in.
    """
    stamps = user.get("rc_extensions") or []
    cutoff = now - timedelta(days=365)
    return sum(1 for s in stamps
               if (s if s.tzinfo else s.replace(tzinfo=timezone.utc)) > cutoff)


def record_extension(user: dict, now: datetime) -> None:
    users.update_one({"_id": user["_id"]},
                     {"$push": {"rc_extensions": now},
                      "$set": {"updated_at": now}})
    user.setdefault("rc_extensions", []).append(now)


def process_referral_reward(referral: dict, now: datetime | None = None) -> dict:
    """Grant both sides and settle the referral's status.

    Each side is attempted independently so a failure on one never blocks or
    repeats the other, and the referral only reaches REWARDED when both are
    confirmed. Anything short of that stays QUALIFIED, which is the retryable
    state — the next webhook delivery resumes from exactly here, and a 500 from
    the webhook is what asks RevenueCat to send one.
    """
    now = now or utcnow()
    fresh = referrals.find_one({"_id": referral["_id"]}) or referral

    if fresh.get("status") == REFERRAL_REWARDED:
        rlog("reward_already_complete", referral_id=fresh["_id"])
        return fresh

    rlog("qualification_started", referral_id=fresh["_id"],
         referrer=fresh["referrer_user_id"], referred=fresh["referred_user_id"])

    referred_ok, referred_err = grant_referral_side(fresh, "referred", now)
    referrer_ok, referrer_err = grant_referral_side(fresh, "referrer", now)

    if referred_ok and referrer_ok:
        referrals.update_one(
            {"_id": fresh["_id"]},
            {"$set": {"status": REFERRAL_REWARDED, "rewarded_at": now, "updated_at": now}},
        )
        rlog("rewarded", referral_id=fresh["_id"], days=REFERRAL_REWARD_DAYS)
        notify(
            f"🎁 <b>Referral rewarded</b>\n"
            f"Both users received {REFERRAL_REWARD_DAYS} extra days.\n"
            f"Code: {esc(fresh.get('referral_code'))}"
        )
    else:
        rlog("reward_failed", referral_id=fresh["_id"],
             referred_ok=referred_ok, referrer_ok=referrer_ok)

    return referrals.find_one({"_id": fresh["_id"]}) or fresh


def qualify_referral(referral: dict, event_id: str | None, now: datetime | None = None) -> dict:
    """Move a PENDING referral to QUALIFIED, then reward it.

    The status transition is a conditional update, so two concurrent webhook
    deliveries cannot both "win" the qualification — but both may safely proceed
    into `process_referral_reward`, which is itself idempotent per side.
    """
    now = now or utcnow()
    referrals.update_one(
        {"_id": referral["_id"], "status": REFERRAL_PENDING},
        {"$set": {"status": REFERRAL_QUALIFIED, "qualified_at": now,
                  "qualifying_event_id": event_id, "updated_at": now}},
    )
    updated = referrals.find_one({"_id": referral["_id"]}) or referral
    return process_referral_reward(updated, now)


# ── Serialisation ─────────────────────────────────────────────────────────

def public_referral(referral: dict, viewer_id, name_lookup: dict | None = None) -> dict:
    """One row of the referral list.

    Shows the *other* party's first name only. A referral list is not a reason to
    hand out full names or email addresses of people who never agreed to that.
    """
    is_referrer = referral["referrer_user_id"] == viewer_id
    other_id = referral["referred_user_id"] if is_referrer else referral["referrer_user_id"]
    full_name = (name_lookup or {}).get(other_id) or ""
    first_name = full_name.strip().split(" ")[0] if full_name.strip() else None

    granted = referral.get("referrer_reward_granted_at") if is_referrer \
        else referral.get("referred_reward_granted_at")

    return {
        "id": str(referral["_id"]),
        "role": "referrer" if is_referrer else "referred",
        "name": first_name,
        "status": referral.get("status", REFERRAL_PENDING),
        "reward_granted": bool(granted),
        "days_earned": REFERRAL_REWARD_DAYS if granted else 0,
        "created_at": as_iso(referral.get("created_at")),
        "qualified_at": as_iso(referral.get("qualified_at")),
        "rewarded_at": as_iso(granted),
    }


# ── Routes: referrals ─────────────────────────────────────────────────────

@app.get("/referrals/me")
@require_auth
def referral_me():
    """This user's code plus everything that's happened with it.

    Generates the code on first access, which is how accounts that predate the
    feature get one without a migration.
    """
    code = ensure_referral_code(g.user)

    sent = list(referrals.find({"referrer_user_id": g.user_id}).sort("created_at", ASCENDING))
    received = referrals.find_one({"referred_user_id": g.user_id})

    rows = sent + ([received] if received else [])
    other_ids = [r["referred_user_id"] for r in sent]
    if received:
        other_ids.append(received["referrer_user_id"])
    name_lookup = {
        u["_id"]: u.get("name") or ""
        for u in users.find({"_id": {"$in": other_ids}}, {"name": 1})
    } if other_ids else {}

    days_earned = REFERRAL_REWARD_DAYS * sum(
        1 for r in sent if r.get("referrer_reward_granted_at")
    )
    # Only count the referred side when it was an actual grant. Under the default
    # policy their benefit is the discounted paywall, not days — counting it would
    # tell them they earned 7 days they never got.
    if (received and received.get("referred_reward_granted_at")
            and received.get("referred_reward_mode") not in ("discounted_paywall", "skipped_deleted")):
        days_earned += REFERRAL_REWARD_DAYS

    return jsonify(
        referral_code=code,
        reward_days=REFERRAL_REWARD_DAYS,
        total_referrals=len(sent),
        completed_referrals=sum(1 for r in sent if r.get("referrer_reward_granted_at")),
        total_days_earned=days_earned,
        applied_code=received.get("referral_code") if received else None,
        applied_status=received.get("status") if received else None,
        referrals=[public_referral(r, g.user_id, name_lookup) for r in rows],
    )


@app.post("/referrals/validate")
def referral_validate():
    """Is this code real? Unauthenticated so the account-creation screen can give
    instant feedback before signup has happened.

    Returns nothing identifying — only whether the code resolves. Confirming a
    code exists is inherent to the feature, but there's no reason to also leak who
    owns it. There is no rate limiting in this app yet; if referral-code
    enumeration ever matters, throttle here and on /auth/check-email together.
    """
    data = request.get_json(silent=True) or {}
    code = normalize_referral_code(data.get("code"))
    if not code:
        return jsonify(valid=False, error="code is required"), 400
    owner = users.find_one({"referral_code": code, "is_deleted": False}, {"_id": 1})
    return jsonify(valid=owner is not None)


@app.post("/referrals/apply")
@require_auth
def referral_apply():
    """Bind this account to a referrer's code. Body: { "code": "ABC123" }

    Every rule the client might be tempted to enforce is enforced here instead —
    the client is never the authority on whether a referral is valid. The reward
    is explicitly *not* granted at this point; that only happens once RevenueCat
    confirms the qualifying purchase.
    """
    data = request.get_json(silent=True) or {}
    code = normalize_referral_code(data.get("code"))
    now = utcnow()

    if not code:
        return jsonify(error="code is required", reason="invalid"), 400

    existing = referrals.find_one({"referred_user_id": g.user_id})
    if existing:
        # Permanent by design: a code cannot be swapped once applied, whether or
        # not it has been rewarded yet.
        same = existing.get("referral_code") == code
        return jsonify(
            error="A referral code has already been applied to this account.",
            reason="already_used",
            applied_code=existing.get("referral_code"),
            status=existing.get("status"),
            same_code=same,
        ), 409

    referrer = users.find_one({"referral_code": code, "is_deleted": False})
    if referrer is None:
        rlog("apply_rejected", user_id=g.user_id, reason="invalid_code")
        return jsonify(error="Invalid referral code.", reason="invalid"), 404

    if referrer["_id"] == g.user_id:
        rlog("apply_rejected", user_id=g.user_id, reason="self_referral")
        return jsonify(error="You can't use your own referral code.", reason="self"), 400

    # Did this user's qualifying purchase already arrive, moments before the code
    # did? RevenueCat won't resend a settled event, so without this the referral
    # would sit PENDING forever. The window is deliberately short: it separates
    # "purchased seconds ago in this session" from "subscribed months ago", which
    # is exactly the line the already-subscribed rule is drawing.
    recent_purchase = revenuecat_events.find_one({
        "user_id": g.user_id,
        "result": "no_referral",
        "received_at": {"$gte": now - timedelta(hours=1)},
    })

    # An account that is already subscribed can't produce a qualifying *first*
    # purchase, so applying a code here would only ever create a referral that can
    # never pay out. Say so now rather than leaving it PENDING forever.
    if recent_purchase is None and rc_configured():
        try:
            if rc_has_active_entitlement(rc_app_user_id_for(g.user), now):
                rlog("apply_rejected", user_id=g.user_id, reason="already_subscribed")
                return jsonify(
                    error="Referral codes can only be applied before your first subscription.",
                    reason="already_subscribed",
                ), 409
        except RevenueCatError as exc:
            # Don't block the user on a RevenueCat outage. The INITIAL_PURCHASE
            # gate in the webhook still prevents an existing subscriber paying out.
            app.logger.warning("Referral apply: entitlement check failed: %s", exc)

    doc = {
        "referrer_user_id": referrer["_id"],
        "referred_user_id": g.user_id,
        "referral_code": code,
        "status": REFERRAL_PENDING,
        "created_at": now,
        "updated_at": now,
        "qualified_at": None,
        "qualifying_event_id": None,
        "referrer_reward_granted_at": None,
        "referred_reward_granted_at": None,
        "referrer_target_expires_at": None,
        "referred_target_expires_at": None,
        "referrer_reward_error": None,
        "referred_reward_error": None,
        "reward_attempts": 0,
    }
    try:
        result = referrals.insert_one(doc)
    except DuplicateKeyError:
        # Lost a race against a concurrent apply — the unique index on
        # referred_user_id is the real enforcement of "one code per account".
        return jsonify(error="A referral code has already been applied to this account.",
                       reason="already_used"), 409

    rlog("applied", referral_id=result.inserted_id, referrer=referrer["_id"],
         referred=g.user_id, code=code)

    doc["_id"] = result.inserted_id
    if recent_purchase is not None:
        rlog("applied_after_purchase", referral_id=result.inserted_id,
             event_id=recent_purchase["_id"])
        doc = qualify_referral(doc, recent_purchase["_id"], now)

    return jsonify(
        status="applied",
        reward_days=REFERRAL_REWARD_DAYS,
        referral={"code": code, "status": doc.get("status", REFERRAL_PENDING)},
    ), 201


@app.post("/revenuecat/link")
@require_auth
def revenuecat_link():
    """Record the RevenueCat app user id the SDK resolved to on this device.

    The app calls `Purchases.logIn(<user id>)`, so this is usually just the Mongo
    id echoed back — but installs that purchased while anonymous keep their
    `$RCAnonymousID:...` as the customer's real identity, and storing whatever the
    SDK reports is what lets the webhook find the right user either way.
    """
    data = request.get_json(silent=True) or {}
    app_user_id = (data.get("app_user_id") or "").strip()
    if not app_user_id:
        return jsonify(error="app_user_id is required"), 400

    users.update_one(
        {"_id": g.user_id},
        {"$set": {"rc_app_user_id": app_user_id, "updated_at": utcnow()}},
    )
    rlog("rc_linked", user_id=g.user_id, app_user_id=app_user_id)
    return jsonify(status="linked")


# ── Routes: RevenueCat webhook ────────────────────────────────────────────

# Purchase events that can qualify a referral. RENEWAL is included only for the
# trial-doesn't-count configuration, where the first paid renewal is the
# qualifying moment.
RC_QUALIFYING_EVENTS = {"INITIAL_PURCHASE", "NON_RENEWING_PURCHASE"}


def rc_event_qualifies(event: dict) -> tuple[bool, str]:
    """Whether this event is the referred user's first qualifying purchase."""
    kind = (event.get("type") or "").upper()
    period = (event.get("period_type") or "").upper()

    if not REFERRAL_ALLOW_SANDBOX and (event.get("environment") or "").upper() == "SANDBOX":
        return False, "sandbox"

    if kind in RC_QUALIFYING_EVENTS:
        if period == "TRIAL" and not REFERRAL_QUALIFY_ON_TRIAL:
            return False, "trial_not_qualifying"
        return True, kind
    # Trials excluded: the conversion to paid is the qualifying event instead.
    if kind == "RENEWAL" and not REFERRAL_QUALIFY_ON_TRIAL and period == "NORMAL":
        return True, "RENEWAL_AFTER_TRIAL"
    return False, kind or "unknown"


@app.post("/webhooks/revenuecat")
def revenuecat_webhook():
    """RevenueCat → us. The only thing that can trigger a referral reward.

    Deliberately not client-triggered: the app may be force-closed the instant the
    purchase completes (spec case D), so the reward has to ride a server-to-server
    event that RevenueCat will retry until we acknowledge it.

    Retry safety has two layers. Event ids are the `_id` of `revenuecat_events`, so
    a redelivery of an already-*settled* event short-circuits before touching a
    referral. An event that was received but whose reward failed is deliberately
    allowed to reprocess, because the per-side guards in `grant_referral_side`
    make that safe and it's how a transient RevenueCat failure heals itself.
    """
    # Shared-secret auth. Fails closed: an unconfigured deploy rejects everything
    # rather than accepting unauthenticated reward triggers from the internet.
    if not REVENUECAT_WEBHOOK_AUTH:
        app.logger.error("RevenueCat webhook hit but REVENUECAT_WEBHOOK_AUTH is unset")
        return jsonify(error="Webhook not configured"), 503
    provided = request.headers.get("Authorization", "")
    if not hmac.compare_digest(provided, REVENUECAT_WEBHOOK_AUTH):
        rlog("webhook_unauthorized")
        return jsonify(error="Unauthorized"), 401

    payload = request.get_json(silent=True) or {}
    event = payload.get("event") or {}
    event_id = str(event.get("id") or "")
    kind = (event.get("type") or "").upper()
    app_user_id = event.get("app_user_id") or ""
    now = utcnow()

    if not event_id:
        return jsonify(error="event.id is required"), 400

    # Layer 1: has this exact event already been settled?
    prior = revenuecat_events.find_one({"_id": event_id})
    if prior and prior.get("result") in ("rewarded", "ignored", "no_referral", "not_qualifying"):
        rlog("webhook_duplicate_ignored", event_id=event_id, result=prior.get("result"))
        return jsonify(status="duplicate", result=prior.get("result")), 200

    if prior is None:
        try:
            revenuecat_events.insert_one({
                "_id": event_id,
                "type": kind,
                "app_user_id": app_user_id,
                "environment": event.get("environment"),
                "period_type": event.get("period_type"),
                "received_at": now,
                "result": "processing",
            })
        except DuplicateKeyError:
            # Concurrent redelivery beat us to the insert. The loser bails out;
            # the winner is mid-flight and will settle it.
            rlog("webhook_duplicate_race", event_id=event_id)
            return jsonify(status="duplicate"), 200

    def settle(result: str, http_status: int = 200, **extra):
        revenuecat_events.update_one(
            {"_id": event_id},
            {"$set": {"result": result, "processed_at": utcnow(), **extra}},
        )
        return jsonify(status=result, **{k: str(v) for k, v in extra.items()}), http_status

    rlog("webhook_received", event_id=event_id, type=kind, app_user_id=app_user_id)

    qualifies, reason = rc_event_qualifies(event)
    if not qualifies:
        return settle("not_qualifying", 200, detail=reason)

    user = user_from_rc_ids([
        app_user_id,
        event.get("original_app_user_id") or "",
        *(event.get("aliases") or []),
    ])
    if user is None:
        # Not an error: plenty of purchases come from users with no referral, and
        # 200 stops RevenueCat retrying something that will never resolve.
        rlog("webhook_user_unmapped", event_id=event_id, app_user_id=app_user_id)
        return settle("ignored", 200, detail="no matching user")

    # Keep the mapping fresh — this is often the first time we learn the real id.
    # The transaction id is cached for a second reason: extending a renewal date
    # is addressed by transaction, and a *referrer* has no webhook in flight when
    # their reward is granted. Harvesting it from whatever event we do see is what
    # lets their billing date move rather than silently falling back to a
    # promotional entitlement.
    patch = {}
    if app_user_id and user.get("rc_app_user_id") != app_user_id:
        patch["rc_app_user_id"] = app_user_id
    txn = event.get("transaction_id") or event.get("original_transaction_id")
    if txn and user.get("rc_transaction_id") != txn:
        patch["rc_transaction_id"] = txn
    if patch:
        patch["updated_at"] = now
        users.update_one({"_id": user["_id"]}, {"$set": patch})
        user.update(patch)

    referral = referrals.find_one({"referred_user_id": user["_id"]})
    if referral is None:
        # Record who it was for. If the code lands moments later (a slow
        # /referrals/apply racing a fast purchase), `referral_apply` finds this
        # and qualifies immediately instead of leaving a referral that can never
        # pay out — RevenueCat will not resend a settled event.
        return settle("no_referral", 200, detail="user was not referred",
                      user_id=user["_id"])

    if referral.get("status") == REFERRAL_REWARDED:
        rlog("webhook_already_rewarded", event_id=event_id, referral_id=referral["_id"])
        return settle("rewarded", 200, referral_id=referral["_id"])

    if referral.get("status") == REFERRAL_INVALID:
        return settle("ignored", 200, detail="referral invalidated")

    rlog("purchase_detected", event_id=event_id, referral_id=referral["_id"],
         referred=user["_id"], type=kind)

    settled = qualify_referral(referral, event_id, now)

    if settled.get("status") == REFERRAL_REWARDED:
        return settle("rewarded", 200, referral_id=settled["_id"])

    # Case A / B: qualified but at least one extension failed. 500 asks RevenueCat
    # to redeliver, which retries only the side that hasn't been granted.
    revenuecat_events.update_one(
        {"_id": event_id},
        {"$set": {"result": "reward_pending", "processed_at": utcnow(),
                  "referral_id": settled["_id"]}},
    )
    return jsonify(status="reward_pending", referral_id=str(settled["_id"])), 500


# ── Entrypoint ────────────────────────────────────────────────────────────

ensure_indexes()

if __name__ == "__main__":
    port = int(os.getenv("PORT", "8000"))
    debug = os.getenv("FLASK_ENV") == "dev"
    app.run(host="0.0.0.0", port=port, debug=debug)
