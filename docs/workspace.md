# Workspace: the reviewed tools

[Home](../README.md) · [The live panel](live.md) · [Model access](model-access.md)

These tools came before the [live panel](live.md). Each one asks you to review what will be sent and what will change. They are useful for a careful single edit and for finding out what an app exposes to Accessibility. Open them with **More → Workspace** in the panel.

## What is there
**Find a passage on an open page.** Start at the top of an article. In **Studio → Offline → Find on page**, enter a topic such as “Mars rotation in hours”, choose the app and review the page. Check **Then draft the slide offline** to get a preview in the same run. Volaire can scroll up to six times. It stops when the visible text supports a match. You can add a page credit and review a separate send to Keynote.

**Apps → Transfer** can find the passage and copy it into a named native field. Add the source and destination in order, leave controls unmarked and try “Copy the attendance figures into Caption” with the actual field name. Turn on **Find on page before transfer**. Approve the search first, then check the exact replacement before writing. **Apps → One step** can also match one exact website control on a fully readable page.

**Choose the apps and type a goal.** Leave the controls unmarked. Volaire uses labels and Accessibility roles on this Mac to suggest what to use. Mark controls only if you want to narrow its choices. Check the suggested labels and exact text before sharing anything with ChatGPT. Approve the actions separately.

**Apps → Discover** looks for a control that isn’t visible yet. Review where Volaire may look and what it should do when it finds the exact label. It checks the window after each change, skips unused steps and stops if a control is ambiguous.

**Apps → Autopilot** can carry out up to eight reviewed changes across four running Mac apps. It uses live Accessibility controls. Exact radio-button and checkbox commands stay on the Mac. More flexible wording can use a single reviewed ChatGPT request for the whole plan.

**One step** retains the wider set of individually reviewed actions, including text replacement. This prototype uses typed commands. Voice, free-form visual interaction and independent navigation across unfamiliar sites remain goals.

## Use ChatGPT in Workspace

1. In **Workspace → Account**, choose **Continue with ChatGPT**. In the system browser select the intended account and allow Volaire to use your plan. Return to Volaire. A model list confirms discovery. No inference runs on sign-in.
2. Use **Manage usage** to check account limits, credits and automatic top-ups. ChatGPT controls how requests are charged. Volaire never changes these settings.
3. Choose **Test connection**. Review the fictional request. Either allow credit use for this request or confirm you have ruled it out in ChatGPT. Choose **Send test once**. **Apps test passed** means the model returned the expected action and text. No Accessibility permission is needed for this check.
4. Go to **Apps → Autopilot → ChatGPT**. Describe the changes you want and choose **Review plan**. Exact commands stay local even with ChatGPT selected. Otherwise inspect the request, including any evidence and switch states, before choosing **Send once**. Check the ordered changes separately before running them.
5. In **One step**, use **Review request** for a single proposal. For a follow-up, check the fresh choices. Under **Activity**, choose **Include in next request** for any verified steps the model should know about. Check the outgoing text again. No follow-up is sent automatically.

See [plan access and spending limits](model-access.md) for session expiry, supported accounts and troubleshooting.

## Try Discover

1. In Clock, start on the Stopwatch tab with the stopwatch stopped. In **Apps → Add app**, choose Clock, then **Discover → On device**.
2. Leave everything unmarked. Type “Find Add a clock”. Choose **Review search**. The only change should be selecting World Clock. Choose **Run search**. Volaire should find the new button and leave it untouched.
3. To return directly, choose **Autopilot** and ask “Select Stopwatch in Clock.” Check the proposed action. The stopwatch should remain stopped.

In a non-sensitive test window, try **Find**, **Turn on**, **Turn off** or **Select** followed by one full label. With multiple apps, include “in App” at the end. Volaire ranks likely tabs, closed sections and matching display switches. If it has no useful clue, it can propose several tabs or sections. In **ChatGPT** mode review one request before reviewing the proposed search. Newly exposed views stay local.

**Run search** can change the named destination without another prompt. Navigation choices may have real effects, even when you use **Find**. Avoid sensitive settings. **Stop** (⌘.) prevents further actions. Earlier changes remain in place.

## Try the Apps workspace

1. Open two apps with non-sensitive standard windows. For the tested example, start Clock on Stopwatch and open Font Book with its filter bar hidden. Keep both visible.
2. Choose **Add app** for each. Check that the controls you want appear. A partial view can hide duplicates. If prompted, follow the Accessibility instructions below.
3. Choose **Autopilot → On device**. Enter “Select World Clock in Clock, then turn on Show filter bar in Font Book.” Choose **Review plan**. Check both changes and choose **Run 2 steps**. No controls need to be marked for this local command.
4. For the return trip try “Turn off Show filter bar in Font Book, then select Stopwatch in Clock.” Check both apps yourself. For text transfers switch to **One step**, choose **Visible text**, pick a source, then review a **Replace** action on the destination. Replacement overwrites the entire field and can remove formatting.

**Stop** cancels pending work. An action already sent can still take effect. If the result is uncertain, inspect the app before continuing. **Clear** forgets activity and unresolved warnings. It does not undo actions.

## Try Studio with a real document

Studio keeps its own writers for Keynote and TextEdit.

1. In **Studio**, keep **Offline** selected. Use **Find on page** to locate a passage, **Read visible text** on the current section of an article, paste a short passage into **Source text**, or highlight text in TextEdit and choose **Get selection → TextEdit**. Click **Draft from source**. Check the numbers and source.
2. Open one new, untitled wide presentation in Keynote. Use the standard English Title slide in the Basic White theme with the navigator visible. Leave all three placeholders untouched.
3. In Volaire choose **Send to → Keynote**, inspect the edits, then choose **Write to Keynote**. Leave Keynote in front until the edit finishes. Both destination apps can autosave to iCloud. Use non-sensitive test text.
4. Edit the headline directly in Keynote and press Escape. In Volaire, choose **Change layout**, optionally type a `Detail: …` revision and press Return. Send again. The review should say it is keeping your headline.

For text output, start with one new blank TextEdit document and keep Volaire in front. For a quick offline preview without permissions, try **Sample slide**, **Sample revision** or `Title: The pilot is working` on the fictional report. Offline drafting uses rules to select text and figures. The preview is held in memory. Reset, switching practice targets and quitting discard the draft.

**Accessibility** is required to read another app or write into it. Use **Show app in Finder** and **Accessibility settings** in Volaire. On the tested Mac the settings pane is called **Device Control and Data Access**. Adding Volaire grants broad macOS access. If a rebuilt copy still reports a denied read with the switch on, remove just Volaire from the list, add the exact copy shown in Finder, then choose **Read again**. For a stable local signature, set `VOLAIRE_SIGN_IDENTITY` to your own existing signing identity when building.

**Screen Recording** is used for the current source window during a task. Screen images and automatic OCR stay on the Mac.

**Inspector** only reads. **Open practice window** uses a separate disposable process.

**ChatGPT** is optional. Volaire starts on device. Connecting selects ChatGPT for Apps and Studio until you switch back, sign out or the session ends.
