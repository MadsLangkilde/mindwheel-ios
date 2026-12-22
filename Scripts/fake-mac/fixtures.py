"""Made-up answers for the fake Mac. Everything here is invented sample data."""
import os
import sys
import time

broadcast = lambda name, data: None  # noqa: E731  (set by the server)
# Until when (time.time()) the fake Mac takes no connections, as while MindWheel restarts.
down_until = 0


class Failure(Exception):
    def __init__(self, code, message):
        self.code, self.message = code, message


NOW = time.time()
SCOPES = [
    {"id": "acme", "title": "Overview", "project": "acme", "projectTitle": "Acme Shop", "wide": True},
    {"id": "acme-ios", "title": "iOS", "project": "acme", "projectTitle": "Acme Shop"},
    {"id": "acme-web", "title": "Web", "project": "acme", "projectTitle": "Acme Shop"},
    {"id": "home", "title": "Home", "project": "home", "projectTitle": "Home", "wide": True},
]
SESSIONS = [
    {"id": "s1", "title": "Plan the checkout redesign", "space": "plan", "role": "solo", "scope": "acme", "state": "waiting",
     "busy": False, "updated": NOW - 600, "count": 4, "needsYou": True, "kind": "workItems", "archived": False,
     "question": {"text": "Keep the one-page checkout, or split it into steps?", "options": ["One page", "Steps"]}},
    {"id": "s2", "title": "Research: offline sync options", "space": "plan", "role": "solo", "scope": "acme", "state": "working",
     "busy": True, "updated": NOW - 120, "count": 2, "needsYou": False, "kind": "research", "origin": "acme/research/2026-11-20-sync"},
    {"id": "a1", "title": "Assistant", "space": "plan", "role": "assistant", "scope": "acme", "state": "idle", "busy": False,
     "updated": NOW - 3600, "count": 2, "kind": "assistant"},
    {"id": "s3", "title": "Old question about fonts", "space": "plan", "role": "solo", "state": "idle", "updated": NOW - 40 * 86400,
     "count": 6, "kind": "questions"},
    {"id": "s4", "title": "Archived idea chat", "space": "plan", "role": "solo", "state": "idle", "updated": NOW - 5 * 86400,
     "count": 3, "kind": "ideas", "archived": True},
    {"id": "b1", "title": "#4211 Apple Pay in checkout", "space": "build", "role": "lead", "scope": "acme-ios", "state": "waiting",
     "busy": False, "updated": NOW - 300, "count": 12, "needsYou": True},
    {"id": "b2", "title": "Helper: payment sheet UI", "space": "build", "role": "member", "scope": "acme-ios", "state": "working",
     "busy": True, "updated": NOW - 60, "count": 8, "lead": "b1"},
    {"id": "b3", "title": "#4198 Fix cart badge", "space": "build", "role": "solo", "scope": "acme-web", "state": "idle",
     "updated": NOW - 7200, "count": 5},
]
CHATS = {
    "s1": [{"role": "user", "text": "Help me plan the checkout redesign."},
           {"role": "assistant", "text": "Here's a first cut: **three steps** instead of five. Shall I write the PBIs?"},
           {"role": "user", "text": "Yes, but keep Apple Pay separate."},
           {"role": "assistant", "text": "Done. Two PBIs drafted. Do you want them in the current sprint?"}],
    "p1": [{"role": "user", "text": "Why does checkout crash? Here's the log:\n<pasted-text lines=\"12\">\n"
                                    "2026-12-18 09:14:02 CheckoutViewModel: start payment sheet\n"
                                    "2026-12-18 09:14:02 PaymentSheet: presenting with 3 methods (card, apple-pay, invoice)\n"
                                    "2026-12-18 09:14:03 CartStore: total recalculated 412.50 DKK\n"
                                    "2026-12-18 09:14:03 PaymentSheet: method apple-pay selected\n"
                                    "2026-12-18 09:14:04 ApplePayHandler: merchant session requested\n"
                                    "2026-12-18 09:14:05 ApplePayHandler: merchant session ok\n"
                                    "2026-12-18 09:14:07 ApplePayHandler: authorization returned token (412 bytes)\n"
                                    "2026-12-18 09:14:07 OrderService: POST /orders\n"
                                    "2026-12-18 09:14:08 OrderService: 201 Created order 88213\n"
                                    "2026-12-18 09:14:08 CheckoutViewModel: dismissing sheet\n"
                                    "2026-12-18 09:14:08 Fatal error: Unexpectedly found nil while unwrapping an Optional value in ReceiptView.swift:41\n"
                                    "2026-12-18 09:14:08 Thread 1: EXC_BREAKPOINT (code=1, subcode=0x1a2b3c)\n"
                                    "</pasted-text>\nIt only happens with Apple Pay."},
           {"role": "assistant", "text": "The crash is the receipt reading the order before it is stored:\n\n"
                                         "```text\nFatal error: Unexpectedly found nil while unwrapping an Optional value in ReceiptView.swift:41\n```\n\n"
                                         "Make the receipt wait for the order:\n\n"
                                         "```swift\nguard let order = store.order(id: orderId) else { return ProgressView(\"Loading the receipt…\") }\n```"},
           {"role": "user", "text": "What changes, and which error codes?"},
           {"role": "assistant", "text": "**Change from Error to Warning**\n\n"
                                         "1. **Door** must be `open` before the receipt is drawn\n"
                                         "2. See [the checkout guide](https://example.com/guide) for the order states\n"
                                         "   - a _nested_ point about `ReceiptView`\n"
                                         "- [x] crash reproduced\n- [ ] fix reviewed\n\n"
                                         "| Code | Text | What the user sees |\n|---|---|---|\n"
                                         "| 12 | **Not enough** paper | The receipt waits with a spinner until the order is stored |\n"
                                         "| 13 | Order missing | An error with a retry button |"}],
    "a1": [{"role": "user", "text": "What did we decide about login?"},
           {"role": "assistant", "text": "On 12 Nov you decided to keep passwordless login and add passkeys in Q1."}],
}
USAGE = {"brain": "Claude", "limited": False, "checked": NOW - 300, "windows": [
    {"id": "five_hour", "title": "5-hour", "percent": 42, "resetsAt": NOW + 2 * 3600, "status": "allowed"},
    {"id": "seven_day", "title": "Weekly", "percent": 91, "resetsAt": NOW + 3 * 86400, "status": "allowed_warning"}]}
ITEMS = [
    {"id": 4211, "type": "PBI", "title": "Apple Pay in checkout", "state": "Active", "stage": "build", "sprint": "Acme\\Sprint 48",
     "assignee": "You", "mine": True, "url": "https://example.com/4211", "tags": ["payments", "ios"]},
    {"id": 4198, "type": "Bug", "title": "Cart badge shows the wrong count after removing an item", "state": "New",
     "sprint": "Acme\\Sprint 48", "assignee": "You", "mine": True, "url": "https://example.com/4198", "tags": ["web"]},
    {"id": 4150, "type": "PBI", "title": "Order history filters", "state": "New", "sprint": "Acme\\Sprint 49", "assignee": "Sam",
     "mine": False, "url": "https://example.com/4150", "tags": []},
]
ACTIONS = [
    {"name": "overview", "area": "Overview", "risk": "read", "about": "What needs the user now.", "input": {"type": "object", "properties": {"scope": {"type": "string"}}}},
    {"name": "workitem.create", "area": "Backlog", "risk": "external", "about": "Create a work item in the tracker.",
     "input": {"type": "object", "required": ["title"], "properties": {"title": {"type": "string", "description": "What it is"},
               "kind": {"type": "string", "enum": ["pbi", "bug"]}, "description": {"type": "string"},
               "sprint": {"type": "string", "enum": ["current", "next", "none"]}, "scope": {"type": "string"}}}},
    {"name": "workitem.update", "area": "Backlog", "risk": "external", "about": "Change a work item's state, assignee or sprint, or add a comment.",
     "input": {"type": "object", "required": ["id"], "properties": {"id": {"type": "integer"}, "state": {"type": "string"}, "assignee": {"type": "string"}, "comment": {"type": "string"}}}},
    {"name": "factory.start", "area": "Factories", "risk": "write", "about": "Start a software factory.", "input": {"type": "object", "required": ["factory"], "properties": {"factory": {"type": "string"}}}},
    {"name": "factory.stop", "area": "Factories", "risk": "destructive", "about": "Stop a factory.", "input": {"type": "object", "required": ["factory"], "properties": {"factory": {"type": "string"}}}},
    {"name": "reminder.create", "area": "Reminders and Goals", "risk": "write", "about": "Add a reminder.",
     "input": {"type": "object", "required": ["title"], "properties": {"title": {"type": "string"}, "due": {"type": "string"}, "urgent": {"type": "boolean"}, "tags": {"type": "array", "items": {"type": "string"}}}}},
    {"name": "today.plan", "area": "Today", "risk": "read", "about": "The day's plan.", "input": {"type": "object", "properties": {"day": {"type": "string"}}}},
]
STRUCTURE = {"modes": [
    {"id": "plan", "title": "Plan", "sections": [
        {"id": "today", "title": "Today", "icon": "sun.max", "count": 3},
        {"id": "reminders", "title": "Reminders", "icon": "bell", "count": 2},
        {"id": "goals", "title": "Goals", "icon": "flag"},
        {"id": "sessions", "title": "Sessions", "icon": "bubble.left.and.text.bubble.right", "count": 4, "needsYou": 1},
        {"id": "inbox", "title": "Inbox", "icon": "tray", "group": "Planning", "count": 1},
        {"id": "meetings", "title": "Meetings", "icon": "person.2", "group": "Planning"},
        {"id": "facts", "title": "Facts", "icon": "book.closed", "group": "Planning", "count": 12, "needsYou": 2},
        {"id": "followups", "title": "Follow-ups", "icon": "arrow.uturn.forward", "group": "Planning", "count": 3},
        {"id": "backlog", "title": "Backlog", "icon": "list.bullet.rectangle", "group": "Work", "count": 2},
        {"id": "pullRequests", "title": "Pull Requests", "icon": "arrow.triangle.pull", "group": "Work", "count": 1},
    ]},
    {"id": "build", "title": "Build", "sections": [
        {"id": "overview", "title": "Overview", "icon": "binoculars.fill", "needsYou": 1},
        {"id": "factories", "title": "Software Factories", "icon": "gearshape.2", "count": 1, "needsYou": 1},
        {"id": "testing", "title": "Testing", "icon": "checkmark.circle", "needsYou": 1},
        {"id": "scope:acme-ios", "title": "iOS", "icon": "folder", "group": "Sessions", "count": 2, "needsYou": 1},
        {"id": "scope:acme-web", "title": "Web", "icon": "folder", "group": "Sessions", "count": 1},
    ]},
]}
scope = {"current": "acme"}


def run_action(name, p):
    if name == "overview":
        return {"status": "done", "speech": "Two facts wait for you.", "data": {"scope": "acme", "proposedFacts": 2, "followupsMine": 3,
                "followupsWaiting": 1, "workItems": 2, "factoriesRunning": 1, "factoryQuestions": 1, "sessionsWaiting": [SESSIONS[0]]}}
    if name == "calendar.upcoming":
        today = time.strftime("%Y-%m-%d")
        return {"status": "done", "speech": "", "data": {"events": [
            {"id": "e1", "title": "Checkout sync", "scope": "acme", "date": today, "start": "14:00", "end": "14:30",
             "attendees": ["Sam", "Kim"], "online": True, "status": "scheduled", "open": False},
            {"id": "e2", "title": "Design review", "scope": "acme", "date": today, "start": "16:00", "end": "17:00",
             "attendees": [], "online": False, "status": "prepared", "open": False}], "next": "e1"}}
    if name == "workitem.get":
        item = next((i for i in ITEMS if i["id"] == int(p.get("id", 0))), ITEMS[0])
        return {"status": "done", "speech": item["title"], "data": {"item": item, "text": "As a shopper I want to pay with Apple Pay so that checkout is one tap.\n\nAcceptance: works on iPhone and iPad."}}
    if name == "today.plan":
        return {"status": "done", "speech": "Your plan for today.", "data": {"day": time.strftime("%Y-%m-%d"),
                "today": [{"item": 1, "text": "Review the Apple Pay PR", "done": False, "notRelevant": False},
                          {"item": 2, "text": "Answer Sam about the cart bug", "done": True, "notRelevant": False}],
                "toDecide": [{"item": 3, "text": "Passkeys this quarter or next?", "done": False, "notRelevant": False}], "sideGoal": []}}
    if name in ("factory.stop", "workitem.create", "workitem.update") and not p.get("_confirmed"):
        return {"status": "needs_confirmation", "speech": f"Do you want me to run {name}?", "token": f"tok-{name}"}
    return {"status": "done", "speech": f"Done: {name}.", "data": {}}


def _extras():
    """Other fixture modules (fixtures_*.py next to this one), each with optional answer() and run_action()."""
    import glob, importlib, os
    here = os.path.dirname(os.path.abspath(__file__))
    mods = []
    for path in sorted(glob.glob(os.path.join(here, "fixtures_*.py"))):
        mods.append(importlib.import_module(os.path.basename(path)[:-3]))
    return mods


EXTRAS = _extras()


def answer(method, p):
    """(result, [(delay, event, data)]) or (None, []) for an unknown method."""
    for m in EXTRAS:
        if hasattr(m, "answer"):
            r = m.answer(method, p)
            if r is not None and r[0] is not None:
                return r
    if method == "action.run":
        for m in EXTRAS:
            if hasattr(m, "run_action"):
                r = m.run_action(p.get("name"), p.get("params") or {})
                if r is not None:
                    return r, []
    if method in ("hello", "state"):
        return {"name": os.environ.get("MAC_NAME", "Fake Mac"), "version": 3, "brain": "Claude", "scope": scope["current"], "scopes": SCOPES,
                "sections": ["notes", "inbox", "decisions", "meetings", "discussions", "ideas", "research", "facts", "followups", "references", "backlog"],
                "instance": {"id": "work", "name": "Work"}, "launcher": {"port": 7880},
                "features": ["liveVoiceTranscript", "queue", "senders", "testStop", "restart", "dismissQuestion", "archiveAsk", "quickWork", "factoryReview", "update"]
                + ([] if os.environ.get("FAKE_NO_STATS") else ["stats", "progress"]),
                "appVersion": sys.modules["fixtures_update"].UPDATE["running"] if "fixtures_update" in sys.modules else None,
                "owner": {"name": "Robin Example", "email": "robin@example.com", "words": "maple river lantern copper"},
                "you": {"owner": True}}, []
    if method == "usage.get":
        return USAGE, []
    if method == "app.structure":
        return STRUCTURE, []
    if method == "sessions.list":
        out = [s for s in SESSIONS if p.get("archived") or not s.get("archived")]
        return {"sessions": out}, []
    if method == "session.get":
        items = CHATS.get(p.get("id"), [])
        since = int(p.get("since") or 0)
        s = next((x for x in SESSIONS if x["id"] == p.get("id")), {"id": p.get("id"), "title": "Session"})
        return {"session": {**s, "busy": False}, "items": items[since:], "count": len(items)}, []
    if method == "session.send":
        sid = p["id"]
        CHATS.setdefault(sid, []).append({"role": "user", "text": p["text"]})
        def reply():
            CHATS[sid].append({"role": "assistant", "text": f"Got it: “{p['text']}”. (A pretend answer.)"})
            return {"id": sid, "count": len(CHATS[sid]), "busy": False, "state": "idle"}
        return {"sent": True}, [(0.8, "session.changed", reply)]
    if method == "session.new":
        sid = f"n{len(SESSIONS)}"
        SESSIONS.insert(0, {"id": sid, "title": p.get("title") or "New session", "space": p.get("space", "plan"), "role": "solo",
                            "state": "working", "busy": True, "updated": time.time(), "count": 1, "kind": "questions"})
        CHATS[sid] = [{"role": "user", "text": p.get("message", "")}]
        return {"id": sid}, []
    if method == "session.archive":
        for s in SESSIONS:
            if s["id"] == p["id"]:
                s["archived"] = bool(p.get("archived"))
        return {"archived": bool(p.get("archived"))}, []
    if method == "assistant.open":
        if p.get("new"):
            CHATS["a1"] = []
        return {"session": SESSIONS[2], "created": bool(p.get("new"))}, []
    if method == "tracker.items":
        items = [i for i in ITEMS if i["mine"] or not p.get("mine")]
        return {"me": "You", "items": items}, []
    if method == "actions.list":
        return {"areas": ["Overview", "Backlog", "Factories", "Reminders and Goals", "Today"], "actions": ACTIONS, "confirmsRisky": True}, []
    if method == "action.run":
        return run_action(p.get("name"), p.get("params") or {}), []
    if method == "action.confirm":
        return {"status": "done", "speech": "Done, after your yes.", "data": {}}, []
    if method == "action.cancel":
        return {"status": "cancelled", "speech": "Cancelled."}, []
    if method == "review.list":
        return {"cards": []}, []
    return None, []


def binary(data):
    pass
