# Voyager survey

The app's survey popup asks the questions the Voyager website serves at `/api/survey` and posts the answers back there. The website owns the backend (the question list, validation and where responses are stored); its repo documents that side.

## The `/api/survey` contract

The app calls `:survey_url`: `https://voyager.swmansion.com/api/survey`, or `http://localhost:4321/api/survey` in dev, so the website must be running locally.

**`GET`** returns the survey, fetched once per app run (`Survey.fetch/0`; Req retries transient errors):

```json
{
  "version": 3,
  "questions": [
    {"type": "scale", "id": "enjoyment", "label": "…", "required": true, "options": ["1", "2", "3", "4", "5"], "lowLabel": "…", "highLabel": "…"},
    {"type": "multiple", "id": "blockers", "label": "…", "options": ["…"], "max": 2},
    {"type": "text", "id": "feedback", "label": "…", "maxLength": 2000}
  ]
}
```

`id` is `[a-z_]+`, `max` is optional, and only `scale` questions can be required. A non-200 reply, an empty `questions` list or any question the app can't parse hides the survey button until the app restarts; to take the survey down, return 404 or an empty list.

**`POST`** sends the answers as JSON (`Survey.submit/2`):

```json
{
  "choices": {"enjoyment": ["4"], "connect_targets": ["Kubernetes"], "blockers": ["Slow on my nodes"], "missing_features": ["Logs"]},
  "feedback": "Nice & fast",
  "app": {"version": "0.3.0", "os": "macos", "install_id": "…"}
}
```

Every choice question is sent, unanswered ones as `[]`, and every text question as a string. `install_id` is blank while telemetry is off. The website replies:

| Status | Meaning | App |
|---|---|---|
| 200 `{"ok": true}` | Recorded | Moves the survey to `completed`, shows "Thank you for your feedback" |
| 400 | Invalid answers: a missing required answer, picks over `max`, a malformed body | Failed-send warning |
| 413 | Body too large | Failed-send warning |
| 502 | The response wasn't recorded | Failed-send warning |
| 503 | The survey backend isn't configured | Failed-send warning |

The website drops an unknown label and keeps the rest of the response, so a running app with an older survey still sends. A new question type (outside `scale`, `multiple`, `text`) needs app code, or the app rejects the whole survey. A new `version` starts everyone's state over.

## States and timers

The `:survey` setting holds `%{version: 3, state: "nudged"}`. The state only moves forward: new (nothing stored, or another version) → `nudged` → `prompted` → `dismissed` → `completed`. A failed save is logged and keeps the stored state.

| State | Survey button | Popup opens itself | Connect page popup |
|---|---|---|---|
| new | static dot | after 180 s | |
| `nudged` | static dot, bumps every 8 s | after 180 s | once per run |
| `prompted` | static dot | | once per run |
| `dismissed` | static dot | | |
| `completed` | hidden | | |

- 30 s after a node connects the state becomes `nudged`; 180 s after, the popup opens. Both count from `Session.connected_at`, so moving between node pages waits only for what is left.
- Once the popup is on screen it pushes `survey-shown`, which moves a new or `nudged` survey to `prompted`: the bump stops and the popup no longer opens itself. A popup that never reached the screen opens again.
- The connect page opens the popup on load while `nudged` or `prompted` and no node is connected, at most once per app run (`Survey.offer?/1`, `Survey.mark_offered/0`). If the startup update check opens its popup too, whichever popup reached the screen first stays and the other waits until it closes.
- Closing the popup unsent sets `dismissed`. A send sets `completed` inside `Survey.submit/2`, in a task that outlives the page, so a redirect mid-send still records it.
- The bump is a Dock-style bounce (`motion-safe:animate-bump` in `app.css`), none under reduced motion.

## The popup

- One question per page with "Step X of Y", Back, Next and, on the last page, Send. Answers survive Back, Next and closing the popup.
- Next stays `aria-disabled` while the page's required question is unanswered, with a hint; activating it focuses the question and shows why. A `max` question disables the other boxes at `max` picks, and each change cuts picks over `max` on the server (`Survey.cap_picks/3`).
- A failed send shows "Couldn't send your answers. Please try again." and keeps focus on Send. Done after a send hides the survey button and focuses `<main>` (the "Connect to a node" heading on the connect page).
- The missing-answer cue is base-content text with an error icon because `text-warning` and `text-error` fail light-theme contrast, and `.modal`'s `grid-rows-1` lets `max-h-11/12` keep the footer visible at 200% zoom.

## Where the code lives

| File | Role |
|---|---|
| `lib/voyager/services/survey.ex` | Fetches and caches the survey, posts answers, owns the `:survey` setting (`state/1`, `advance/2`, `nudge/1`), decides when the popup opens itself (`prompt?/1`, `offer?/1`, `mark_offered/0`), caps picks (`cap_picks/3`) |
| `lib/voyager_web/hooks/survey_hook.ex` | `on_mount` hook for the `:app` and `:connect` live_sessions: fetch, timers, popup state and events, the send |
| `lib/voyager_web/components/survey_components.ex` | The survey button and the popup |
| `lib/voyager_web/components/shell.ex`, `layouts.ex` | Place the button in the topbar and the popup in `Layouts.app` and `Layouts.connect` |
| `config/config.exs`, `config/dev.exs` | `:survey_url` |
| `config/test.exs`, `test/support/survey_fakes.ex`, `test/support/conn_case.ex` | Stub Req with `Req.Test`: a sample survey, and a down website by default in LiveView tests |
| `test/voyager/services/survey_test.exs`, `test/voyager_web/hooks/survey_hook_test.exs` | Service and end-to-end tests |
