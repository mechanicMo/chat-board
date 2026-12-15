"""Writes made-up chats for Chat Board screenshots. Nothing here is a real chat, person or business.

    python3 demo/make-demo.py <folder>
    CHAT_BOARD_DEMO=<folder> ChatBoard --snapshot out.png --width 420
"""
import json, os, sys, time

root = sys.argv[1]
now = time.time() * 1000
min_ = 60 * 1000

# (title, kind, line, minutes since it finished, unread, parent index, focused rank)
# Titles follow `[tag] project - task`, so the board groups them into sections and project cards.
chats = [
    ("[client] bakery site - fix the menu page", "question",
     "Should the seasonal menu replace the regular one, or sit above it?", 2, True, None, 0),
    ("[client] bakery site - compress the photos", "ready",
     "Photos shrunk from 48 MB to 6 MB and the page loads in under a second.", 9, True, 0, 0),
    ("[client] dog groomer - add booking reminders", "working", "", 0, False, None, 0),
    ("[biz] blog - draft the launch post", "your_move",
     "Left: you pick which of the two openings to keep.", 14, True, None, 0),
    ("[client] bakery site - new menu page", "your_move",
     "Left: you OK the merge, then I put the menu page live.", 9, True, None, 0),
    ("[side] recipe app - add search", "question",
     "Should search match ingredients too, or only titles?", 21, False, None, 0),
    ("[client] yoga studio - class schedule bug", "ready",
     "Fixed the Sunday classes showing on Monday and checked it on a phone.", 33, False, None, 0),
    # Waiting over an hour: its age turns bold with a clock (coldAfterMinutes, default 60).
    ("[life] garage - plan the shelving", "your_move",
     "Left: you measure the back wall so I can size the shelves.", 190, False, None, 0),
    ("[biz] website - new pricing page", "working", "", 0, False, None, 0),
    ("[client] dog groomer - test the reminder texts", "ready",
     "All three reminder texts sent to the test phone on time.", 58, False, 2, 0),
    ("[side] recipe app - import from a link", "your_move",
     "Left: you pick which two sites to support first.", 66, False, None, 0),
    ("[side] recipe app - shopping list", "working", "", 0, False, None, 0),
    ("[side] recipe app - meal plan export", "ready",
     "Exports a week of meals to a printable PDF.", 72, False, None, 0),
    # The chat open beside the board, drawn as the highlighted current chat.
    ("[side] chat board - write the readme", "working", "", 0, False, None, 1),
    # Three side chats of the pricing page: a family that starts folded, with the one waiting on you still showing.
    ("[biz] website - pricing lane: copy", "working", "", 0, False, 8, 0),
    ("[biz] website - pricing lane: layout", "working", "", 0, False, 8, 0),
    ("[biz] website - pricing lane: checkout", "your_move",
     "Left: you pick monthly or yearly as the default.", 5, True, 8, 0),
]

# The end-of-turn box's buttons for some questions. A question with one or two shows them on the board;
# the recipe app's search question has none, so it stays a plain line.
buttons = {0: [{"action": None, "label": "Replace it"}, {"action": None, "label": "Sit above it"}]}

# An orange chat whose only open item is a go-ahead names the step, and the board draws one button for it.
go_aheads = {"[client] bakery site - new menu page": "merge and put it live"}

# What each waiting chat says comes next, joined into its folded card's summary.
next_steps = {"[client] bakery site - new menu page": "OK putting the menu page live",
              "[side] recipe app - import from a link": "pick the first two sites to support",
              "[biz] blog - draft the launch post": "choose an opening for the post"}

pull_requests = {"[client] bakery site - new menu page": (12, "OPEN"),
                 "[client] yoga studio - class schedule bug": (9, "MERGED")}

records = os.path.join(root, "records", "demo")
rows = os.path.join(root, "share", "rows")
os.makedirs(records, exist_ok=True)
os.makedirs(rows, exist_ok=True)

for i, (title, kind, line, ago, unread, parent, focused) in enumerate(chats):
    local, cli = f"local_demo{i:02d}", f"demo-cli-{i:02d}"
    finished = now - ago * min_
    user_at = finished - 3 * min_
    record = {
        "sessionId": local, "cliSessionId": cli, "title": title, "isArchived": False,
        "cwd": "/Users/demo/projects", "lastActivityAt": finished,
        "lastTurnEdgeAt": finished,
        # Read chats were looked at after they finished; unread ones before.
        "lastFocusedAt": (now - 1000 if focused else min(now - 30_000, user_at if unread else finished + min_)),
    }
    if parent is not None:
        record["spawnedFrom"] = {"sessionId": f"local_demo{parent:02d}"}
    # Pull requests, as Claude records them: the board shows "PR #12" on the row (dimmer once merged).
    if title in pull_requests:
        number, state = pull_requests[title]
        record["prs"] = [{"prNumber": number, "state": state, "repo": "demo/site",
                          "url": f"https://github.com/demo/site/pull/{number}"}]
    row = {"sessionId": cli, "localId": local, "userAt": user_at,
           "repliedAt": finished if kind != "working" else 0,
           "phase": "working" if kind == "working" else "idle"}
    if kind == "question":
        row["turnEnd"] = {"at": finished, "ask": line, "recap": "", "actions": buttons.get(i, [])}
    elif kind == "ready":
        row["verdict"] = {"at": finished, "isDone": True, "left": line}
    elif kind == "your_move":
        row["verdict"] = {"at": finished, "isDone": False, "left": line.removeprefix("Left: ")}
        if title in next_steps:
            row["verdict"]["nextStep"] = next_steps[title]
        if title in go_aheads:
            row["verdict"]["goAhead"] = go_aheads[title]
    json.dump(record, open(os.path.join(records, local + ".json"), "w"))
    json.dump(row, open(os.path.join(rows, cli + ".json"), "w"))

# A chat that reported nothing this turn: the board shows Claude's own one-line summary instead of "Replied at ...".
summary_local, summary_cli = "local_demo90", "demo-cli-90"
finished = now - 26 * min_
json.dump({"sessionId": summary_local, "cliSessionId": summary_cli, "title": "[biz] newsletter - pick this week's topic",
           "isArchived": False, "cwd": "/Users/demo/projects", "lastActivityAt": finished, "lastTurnEdgeAt": finished,
           "lastFocusedAt": finished + min_,
           "postTurnSummary": {"status_category": "blocked", "status_detail": "Three topics drafted",
                               "needs_action": "Pick one of the three topics so I can write it up"}},
          open(os.path.join(records, summary_local + ".json"), "w"))
json.dump({"sessionId": summary_cli, "localId": summary_local, "userAt": finished - 3 * min_, "repliedAt": finished,
           "phase": "idle"}, open(os.path.join(rows, summary_cli + ".json"), "w"))

# The plan's usage limits, as the mod writes them: the readout in the header. Fable is heading past 100 before its reset.
def iso(ms):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(ms / 1000))
day = 24 * 60 * min_
percents = {"5-hour limit": 18, "Weekly · all models": 38, "Weekly · Fable": 61}
json.dump({"at": now - 2 * min_, "plan": "Max",
           "windows": [{"label": "5-hour limit", "percentUsed": 18, "resetsAt": iso(now + 130 * min_)},
                       {"label": "Weekly · all models", "percentUsed": 38, "resetsAt": iso(now + 3.6 * day)},
                       {"label": "Weekly · Fable", "percentUsed": 61, "resetsAt": iso(now + 3.6 * day)}],
           "history": [{"at": now - h * 60 * min_, "percents": {k: max(0, v - h) for k, v in percents.items()}}
                       for h in range(30, 0, -1)]},
          open(os.path.join(root, "share", "usage.json"), "w"))

# Chats archived today, for the folded "Closed today" list at the bottom.
for j, (title, ago) in enumerate([("[client] yoga studio - update the prices", 35),
                                  ("[side] recipe app - fix the login bug", 140),
                                  ("[life] taxes - list the receipts", 400)]):
    local = f"local_demo8{j}"
    json.dump({"sessionId": local, "cliSessionId": f"demo-cli-8{j}", "title": title, "isArchived": True,
               "archiveSetAtMs": now - ago * min_, "cwd": "/Users/demo/projects", "lastActivityAt": now - ago * min_},
              open(os.path.join(records, local + ".json"), "w"))

# Made-up transcripts, for searching inside chats (--search croissant) and the hover (--hover garage).
# Tool output and the app's reminders are in them on purpose: the board must leave those out.
transcripts = os.path.join(root, "projects", "demo")
os.makedirs(transcripts, exist_ok=True)
def said(role, text):
    content = text if role == "user" else [{"type": "text", "text": text}]
    return {"type": role, "message": {"role": role, "content": content}}
talks = {
    "demo-cli-00": [said("user", "<system-reminder>reminder</system-reminder>Can the menu page list the gluten-free croissants first?"),
                    {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "content": "build log"}]}},
                    said("assistant", "Yes. The **gluten-free croissants** now lead the pastry list.")],
    "demo-cli-04": [said("user", "Build the new menu page."),
                    said("assistant", "The new menu page is on its branch with photos and prices. Say go and I'll merge "
                         "it and put it live.")],
    "demo-cli-07": [said("user", "Plan shelves for the back wall of the garage."),
                    said("assistant", "I sketched three layouts: two tall units, one long bench with shelves above, or wall "
                         "rails with bins. All three need the back wall's width. Once you measure it I'll size the shelves "
                         "and make a shopping list.")],
}
for cli, lines in talks.items():
    with open(os.path.join(transcripts, cli + ".jsonl"), "w") as out:
        out.write("\n".join(json.dumps(item) for item in lines) + "\n")

# The order the person dragged them into.
json.dump([f"demo-cli-{i:02d}" for i in (12, 0, 2, 3, 4, 7, 5, 6)], open(os.path.join(root, "share", "order.json"), "w"))
print("wrote", len(chats), "made-up chats to", root)

# Regular Claude chats (the Chat tab), in the shape Claude's own cache keeps them: what the Chat and Both views list.
# (name, hours since the last reply, read it?, Claude project, starred, voice)
def stamp(ms):
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(ms / 1000)) + ".000000Z"

regular = [
    ("Gift ideas for a ten year old", 0.4, True, None, False, False),
    ("Sourdough starter keeps collapsing", 3, False, "Kitchen", False, False),
    ("Is this lease clause normal", 20, False, None, False, False),
    ("Stretching routine for a stiff back", 30, False, None, False, True),
    ("Weekend trip packing list", 50, True, None, False, True),
    ("Pizza dough hydration", 60, True, "Kitchen", False, False),
    ("Explain compound interest simply", 100, False, None, False, False),
    ("Names for a sailboat", 200, True, None, True, False),
    ("How tides work", 300, True, None, False, True),
    ("Fixing a squeaky door", 400, True, None, False, False),
]
claude_chats = []
for i, (name, hours, was_read, project, starred, voice) in enumerate(regular):
    settled = now - hours * 60 * min_
    claude_chats.append({
        "uuid": f"demo-chat-{i:02d}", "name": name, "updated_at": stamp(settled), "created_at": stamp(settled - 20 * min_),
        "last_settled_at": stamp(settled), "last_read_at": stamp(settled + min_ if was_read else settled - 30 * min_),
        "is_starred": starred, "is_archived": False, "is_temporary": False,
        "platform": "VOICE" if voice else "CLAUDE_AI", "project": {"name": project, "uuid": "p-" + project} if project else None,
        "summary": f"A made-up chat about {name.lower()}, with a few follow-up questions and a short plan at the end.",
    })
json.dump(claude_chats, open(os.path.join(root, "claude-chats.json"), "w"))
