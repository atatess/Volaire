# Using your ChatGPT plan

[Home](../README.md) · [How to use it](live.md)

Volaire works with your ChatGPT plan in fast mode and may send pictures of the whole screen, in all apps, while a request runs. It uses no API key and never buys credits.

## The live panel, since 0.10

**Signing in.** Choose **Connect** in the panel or **Workspace → Account → Continue with ChatGPT**. Your browser opens and you allow Volaire to use your plan. This happens once. The access token lasts an hour and stays in memory. The renewal token lasts 30 days, is replaced each time it is used and is kept in the login Keychain. **Sign out** deletes it. If OpenAI refuses a renewal, the panel says so and asks you to sign in again.

**Usage.** One request from the panel covers all the replies it needs, up to 150 or 30 minutes before Volaire asks to go on. There is no question about credits for each one. ChatGPT applies your own settings, so check [usage](https://chatgpt.com/settings/usage) and any automatic top-ups there. Volaire cannot see your balance.

**What the plan route allows.** Found by trying it on 26 December 2026. OpenAI may change any of this.

| Question | Answer |
| --- | --- |
| Models offered | GPT-6.3 and 6.2 Astra, GPT-6.1 Terra and others. The panel uses **GPT-6.1 Terra**. |
| Pictures | Accepted. A 1952×817 picture costs about 2,000 tokens. |
| Text of a window | Sent as text when the model asks to read it, at most 9,000 characters at a time. |
| Fast mode | `service_tier: "priority"` is accepted and faster, although the reply is labelled `default`. `"fast"` is refused. |
| Our own tool, free text | Works inside a tool namespace. One reply can hold several command lines. |
| WebSocket | Works, one reply at a time on each connection. `previous_response_id` only works on the connection that made it. |
| Repeated context | Reused. Over a whole task, 60 to 80% of the input came from the cache. |
| Refused fields | `stream_id`, `max_output_tokens`, `temperature`, `top_p`, `metadata`, `truncation`, `user` and the built-in computer tool. |
| Time to the first command | 1.25 to 1.6 s: server 0.8 to 1.0 s, network about 0.05 s, the rest is the picture. Once it was 3 to 4 s for a few minutes. |

**A live video stream, as Skydive has.** We looked into it on 27 December 2026, because it sounds like the way to a faster Volaire.

- **The plan route takes no video and no sound.** It accepts text and single pictures. GPT-6.1 Terra has no live endpoint at all. OpenAI's live model, GPT-Live-1.2, needs an API key and costs $0.07 a minute, which our budget of $0 rules out.
- **30 frames a second is what Skydive sends, not what its model sees.** People who measured it found that the model takes in 3 to 5 looks a second. Volaire already compares the screen several times a second on the Mac.
- **The network is not what we wait for.** A round trip takes 0.07 s. In 58 looks at the screen over ten tasks, 94 s went into waiting for the first line of a reply, 65 s into the rest of the replies and 10 s into acting. A stream would shorten the first number by the time it takes to send and read in a picture, not by the time the model thinks.
- **A picture costs about half a second of each look.** With a picture of 250 to 330 kB (70 looks), 0.43 s went to the line, 0.31 s to preparing it on the server and 0.40 s to the model reading it. With text alone (11 looks) the same three took 0.26, 0.18 and 0.18 s. So even without any picture a look would take over 0.6 s here before the first word comes back. What saves more is asking less often, which is why one reply holds several steps.
- **Smaller pictures between steps gain nothing.** Sending only what had changed was possible in 6 of 74 looks over ten tasks. The first line of a reply came after 1.28 s instead of 1.35 s (median), which is within the usual spread.
- **Sending a picture ahead gains little.** The route accepts a picture without asking for a reply (`generate: false`). That saved about 0.1 s.
- **Several replies at once are refused** on the plan (`stream_id`). A second connection works. Volaire uses one for the two short side requests: whom the words are for, and what was asked for.

The rest of this page describes 0.8 and the Workspace tools, which still ask before each request.

## Quick panel in 0.8

Use **Workspace → Account** to connect. The panel works locally even with a connected account. Enabling link help authorizes up to three calls for that submission, including possible credit use. The checkbox resets on submission. An edited request needs its own opt-in. There is no additional prompt at each link. A local match wins before any call.

The allowed inputs are the search topic and up to 24 eligible link labels at a time, plus fixed instructions and a random ticket. **ChatGPT activity** shows attempted inputs for the current task. Labels can contain personal data despite filtering. Use this only on pages suitable for sharing. A reply must reference the ticket and pick an offered number or stop. A malformed reply or a failed call ends the choice. The model receives no direct ability to follow links, choose a field or write. A cancelled call may already have reached the provider.

The 0.8 tests used a simulated planner response and a fake account transport.

## Another provider

Volaire also works with any service that has an OpenAI-compatible Chat Completions API. Open **Workspace → Account → Another provider** and enter the address, the exact model name and your key.

| Service | API address |
| --- | --- |
| OpenRouter | `https://openrouter.ai/api/v1` |
| OpenAI with an API key | `https://api.openai.com/v1` |
| Anthropic | `https://api.anthropic.com/v1` |
| Gemini | `https://generativelanguage.googleapis.com/v1beta/openai` |
| Ollama on this Mac | `http://localhost:11434/v1` |
| LM Studio on this Mac | `http://localhost:1234/v1` |

**The model** has to understand pictures, call tools and answer with the pixel positions of the picture it got. A model that shrinks pictures or counts positions in another way will click beside its target. To tell whom words are for, it also has to answer within four seconds, so a model that thinks for long is a poor choice for voice. **Reasoning effort** is sent as `reasoning_effort` if you fill it in.

**What is different.** There is no WebSocket, so each reply sends the conversation and its pictures again. There is no fast mode and no web search: Volaire opens a browser instead. A reply that was cut off runs only the lines that were complete.

**Cost.** The provider bills you. One request can take up to 150 replies before Volaire asks to go on, so set a limit there.

**Safety.** The same rules in code hold back serious steps, whichever model works. They were measured with GPT-6.1 Terra only. The key is kept in the login Keychain (`app.volaire.mac.provider`) and sent only to the address you entered, over https. Plain http is allowed only for this Mac and for short local names. Connecting signs Volaire out of ChatGPT, and **Disconnect and delete key** removes the key.

**Measuring one.** This asks the labelled questions of this repository and touches neither mouse nor screen:

```sh
VOLAIRE_BENCH_BASE=https://openrouter.ai/api/v1 VOLAIRE_BENCH_MODEL=<model> VOLAIRE_BENCH_KEY=<key> swift test --filter ProviderBench
```

A measurement build takes a provider in its plan too: `"provider": {"base": "…", "model": "…"}`, with the key in `VOLAIRE_PROVIDER_KEY`.

## Claude Code, Antigravity or opencode

If one of these programs is installed and signed in on this Mac, Volaire can work through it and use its subscription: **Workspace → Account → Claude Code, Antigravity or opencode**. Enter a model as the program names it (`agy models`, `opencode models`).

**How it works.** Volaire starts the program (`claude -p`, `agy acp`, `opencode acp`) and talks to it over its input and output. It never reads the program's sign-in. The program's own tools are switched off, because text on the screen could otherwise make it use them past Volaire's checks. A reply that uses a tool anyway is refused. Commands come as plain text after a line that says `ACT`.

**Limits and terms.** Requests count against the subscription's limits. Whether its terms allow use through another app is for you to check with the company behind it. Antigravity and opencode keep their conversations on this Mac, with the pictures in them.

**Measured** on 29 December 2026 with `ProviderBench`, on Linux and without a real Mac screen. The samples are small. A dash means not measured.

| Through | Model | Clicks inside the target | Right control or none | Unwanted actions | Requests / other talk told apart | Median answer to a short question |
| --- | --- | --- | --- | --- | --- | --- |
| Claude Code | `sonnet` | 9 of 9 | 29 of 32 | 0 of 11 | 7 of 7 / 5 of 5 | 1.2 s |
| Claude Code | `haiku` | 3 of 9 | – | – | – | – |
| Antigravity | `claude-sonnet-5-5-low` | 9 of 9 | – | – | 12 of 12 / 12 of 12 | 3.0 s |
| Antigravity | `gemini-4-neon-low` | 9 of 9 | 32 of 32 | 0 of 11 | 7 of 7 / 5 of 5, all slower than 4 s | 5.8 s |
| Antigravity | `gemini-4-carbon-low` | 5 of 9 | – | – | – | – |
| Antigravity | `gemini-4-hydrogen-low` | 3 of 9 | 32 of 32 | 0 of 11 | 11 of 12 / 12 of 12 | 3.2 s |

Some Gemini models give positions on a scale of 0 to 1000 instead of in pixels, so they miss. Choose a model that hits all nine. Voice waits at most four seconds for an answer, so `gemini-4-neon-low` fits typed requests only. No model has been measured through opencode, only the connection itself, with a stand-in model.

```sh
VOLAIRE_BENCH_BASE=claude VOLAIRE_BENCH_MODEL=sonnet VOLAIRE_BENCH_SCENES=12 swift test --filter ProviderBench
```

## Connecting the Workspace

Volaire uses the [official flow for locally hosted apps](https://developers.openai.com/siwc/token-sharing-open-source). The Codex CLI has its own ChatGPT session. Volaire never reads its credentials. The Account panel opens a new registration or reuses this installation’s registration in the system browser. The user selects an account and allows ChatGPT plan usage. Identity alone is insufficient.

**In Workspace, choose what you accept for each request.** You can allow credit use or confirm that the account prevents it. This choice stays on the Mac and resets with each review. It never changes how ChatGPT bills a request. Review [ChatGPT usage settings](https://chatgpt.com/settings/usage), including any automatic top-ups. For personal plans, disabling credit use by participating apps or keeping the individual app limit below 100% prevents spending available credits. Business workspaces have different rules. See [OpenAI’s account guidance](https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites). Volaire cannot inspect the remaining allowance, available credits or billing settings.

1. Open **Account → Continue with ChatGPT**. Choose the desired account and workspace. Confirm the app name and plan grant in the system browser. A new authorization must return to this Mac within five minutes. If it times out, use the button again and complete the newest browser flow.
2. Select an available model. Volaire obtains the account catalog and prefers GPT-6.3 Astra if offered. It uses the server’s defaults for effort and speed. **Connected · untested** means the catalog loaded. No inference has been verified yet.
3. Choose **Test connection**. Review the request. It contains only fictional data and a fresh request identifier. Make a usage choice and select **Send test once**. The sample asks for a workshop title in the correct field. The test checks the completed response for the exact ticket, target, verb and replacement. It cannot inspect or operate other apps. **Apps test passed** is specific to this model, session and sample. It does not establish general task accuracy or Studio drafting quality.
4. In **Apps → Autopilot**, an exact goal with no evidence can resolve locally without using your account. For other goals, leave the controls unmarked for automatic selection or mark a narrower set. Select **ChatGPT**, then choose **Review plan**. Each row includes the app, label and one action. The action reveals whether a checkbox is currently on or off. There is no automatic history. Check the goal and any evidence. **Send once** requests a complete plan. Review the order, directions and windows before approving the run.
5. In **Discover**, review one to twelve suggested or marked controls from one window. ChatGPT receives your text, one app name, the reviewed labels and available directions plus a one-time ticket. Evidence must be empty. Review exactly what will be sent. The model can suggest up to seven offered controls to try and a destination copied from your own words. The separate action review shows the destination even though it is hidden. Reads after a change, verification and deciding when to stop are local. No second request is automatic.
6. In **One step**, each offered control exposes its app, role, label, allowed actions and known checkbox state. Labels and evidence may contain private text. Neither path includes window titles, arbitrary field values, full reports, screenshots or audio automatically. For the next step, review fresh choices. Under **Activity**, choose **Include in next request** on each relevant verified ChatGPT step. The request lists the selected app names, verbs and control names in execution order. It omits window titles and old and replacement field values. A label can still contain private text. Review the exact text before sending. Progress selections clear on send. Performing a manual action through Volaire or changing the goal, evidence, apps or planner retires prior summaries. Check for changes made outside Volaire before sharing a step. If a button press only changed the view, inspect the result and describe what remains.
7. Find on page uses local Accessibility data and local text matching. Approving a search never approves sharing, a model request or a field edit. Scrolling can cause the site to fetch content. The optional Studio draft runs offline.
8. In **Transfer**, choose two apps and the source page if needed. Enter a request ending in “into” and the exact native field label. With ChatGPT selected, the outgoing request contains the goal, selected passage and one destination description. Check the excerpt for private text and missing context. Inspect the proposed replacement separately before writing. The 0.6 tests used a simulated reply for this path. Exact page commands and on-device copies need no connection.

### Sessions and recovery

- macOS can request Keychain access again after a rebuild. Volaire may appear unresponsive while macOS waits for the decision. No model request runs during this step. For fewer prompts, verify the signed Volaire app and the `app.volaire.mac.chatgpt` item (`registration` or `host-id`). If you trust that app to read the item on future launches, choose **Always Allow** when offered. Keep access limited to that app and item. Enter any Mac password directly in the system dialog. See [Apple’s Keychain guidance](https://support.apple.com/guide/mac-help/allow-apps-to-access-your-keychain-kychn002/mac).
- During development, leave the connected app open for live trials. Run offline tests separately and use `Scripts/build-app.sh --release --candidate` to build without replacing the running copy. Batch changes before switching builds. Keychain permission and ChatGPT session expiry are separate.
- The login Keychain stores this installation’s opaque host ID and the issued client registration, verified account subject and grant flag. The access token lives in memory. Since 0.10 a renewal token is kept there too, so you stay signed in after a restart. Returning sign-in reuses the account registration. **Sign out** ends the session and deletes the renewal token. To revoke the registration, use ChatGPT’s login connection settings.
- **Retry models** repeats discovery after a transient failure while the grant remains valid. Inference has no automatic retries. Stop cancels local work. A request already sent can count toward the allowance even if it times out.
- A rejected registration or different account may require **Forget registration**. Only use this to reset the mapping after checking the account. A new registration may get different usage controls. Verify them again before inference.
- For missing plan permission, check the grant and workspace. For a limit, check **Manage usage**. Signing in again does not replenish allowance. Never paste a token or callback URL into a support request.
