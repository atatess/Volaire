# Volaire 0.18: one loop for the whole desktop, typed or spoken

[Home](../README.md) · [What we measured](results.md) · [Your ChatGPT plan](model-access.md) · [Workspace](workspace.md)

Say or type what you want. Volaire looks at the whole screen, works in whatever app or site is needed, checks the result and tells you in a sentence. There is no list of supported commands and nothing to set up for each app.

## Use it

1. Build and open the app ([how](../README.md#run-the-app)). macOS asks for **Accessibility** (on macOS 27 **Device Control and Data Access**, from 27.3 **System & App Protection Override**) and **Screen Recording**. Those two are all Volaire needs.
2. Choose **Connect** and sign in to ChatGPT in your browser. You do this once. Volaire renews the sign-in by itself until you sign out.
3. Press **⌥⇧Space**, type a request and press Return. The field shrinks to one line at the top of the screen that shows the current step, and goes away soon after the work is done.
4. To speak instead, click the microphone in the field. macOS asks once for the **Microphone**. From then on Volaire listens all the time, until you click the microphone again. [More about voice](#speaking-to-it).

| While it works | What happens |
| --- | --- |
| Click the line or press **⌥⇧Space** | You can add or change something. Volaire holds still while you write, then carries on with your words added. |
| Say something | Volaire goes on working while you talk, and your words change its direction: “actually, make that the second one”, “and add the date”. What is done stays done. “Wait” or “no” holds the next step, “stop” ends everything. |
| Use the mouse or keyboard yourself | Volaire drops what it had planned, waits until you stop and looks again. An answer it is just writing is finished, because that needs nothing from your Mac. |
| **⌥⇧.** or Escape twice | Everything stops, from any app. |
| It wants to send, delete, buy, publish or change something | It shows the exact step and waits. Only an everyday switch of the Mac that you named goes without. Say **yes**, press **⌥⇧Return** or click **Go ahead** to allow that one step. [When it asks](#what-it-will-not-do) |

If another app already uses a shortcut, the field shows the one with Control added. When it is done, the line below the answer shows how long it took, the steps and the tokens. Time you spend answering a question or writing a correction is not counted.

Things to try:

- “When was the first iPhone released?”
- “Where do I turn on dark mode here?”
- “Draw me a cat”
- “Sort the files in this folder by what is in them”
- “Make a three-slide Keynote presentation from talk.txt”
- “Find the cheapest direct bus from İstanbul to Ankara tomorrow evening on obilet.com. Stop before choosing a seat.”
- “Put these receipts into a new Numbers table and tell me if anything looks odd”

You can ask something else in between, such as “quick, what is 18 percent of 2,350?”. It answers and carries on. Any language should work. Only English and a little Turkish have been tried.

## What you see

There is no window. Volaire has four things, and all of them go away when they are not needed.

- **Its own pointer**, small, purple and see-through. It glides to where Volaire is about to click, and back into the line at the top when the work is over. Your own pointer is used for the click itself and then returns to where it was, unless you have moved it meanwhile. While the work goes on, it stays as long as something is open that closes without it, such as the menu of a web page. It also stays after pointing at something without a click.
- **A bubble** for answers, questions and remarks. It opens near what it is about, on a calm part of the screen, never on Volaire's drawings, your pointer or the place of the text field. It is light over light apps and dark over dark ones. A result stays until you move the mouse or type, so you find it when you come back. Then it goes away once there was time to read it, but never while your pointer is on it. Move it with the mouse, close it with Escape. **More → Show last answer** brings it back. A question before a serious step waits until you answer.
- **Drawings** over the screen: circles, boxes, arrows, a few words beside something, or a whole picture. They touch nothing and let every click through. They go away when you scroll, change the app, click what was marked, press Escape or say “clear”. If you ask for a drawing in an app, it uses that app.
- **One line** at the top while it works or listens, inside the menu bar if the screen is wide enough. If another app shows something there, it stands beside that. The microphone in it moves with your voice, so you can see that it hears you. While Volaire only listens, the line is no more than its sign and the microphone.

**Questions are answered by Volaire itself**, in the bubble: from what the model knows, from your screen, or with a web search on your ChatGPT plan, which names its source. It answers in the units, the money and the time of your Mac's region. Every link shows the site it opens. It opens a browser when you want to see something there, such as pictures, a map or a page, or when you say so: “pull that up in Chrome”.

**“Show me how”** makes it point at the first thing to use and wait until you have done it, then at the next one. After four minutes without a move it asks whether to go on.

If you share your screen, the others see the bubble, the pointer and the drawings too.

## Speaking to it

Voice needs macOS 26 or later. Everything else works from macOS 14.

- **It starts before you finish.** “Okay, pull up Gemini on Google, and then …” opens Gemini as soon as you go on after its name or pause for a moment. For other requests Volaire already opens what they need while you are still talking, scrolls and looks around, and follows links and tabs that only show something. You can think aloud, as in “open Gemini and look at my projects, or notebooks, I'm not sure what they're called”. Typing, menus and buttons that do something wait for a pause or the end of the sentence, about 1.1 seconds after the last word, or about 2 when it breaks off at “and” or “the”.
- **It works on while you talk to it.** During a task, new words do not stop the work. The step under way is finished, what is done stays, and the next step already takes your words into account. What your words may just be changing waits until it is clear, for example when you go on with “…of the other document”.
- **The words are recognised on this Mac.** English is read by TinyASR, a small open speech model that comes with Volaire, or by the larger Parakeet if it is [on your Mac](../README.md#run-the-app). The dictation macOS brings along listens too: it knows the names of your apps, does all other languages, and takes over if the other one fails. The sound never leaves the Mac and is never stored. ChatGPT gets the words, as it does when you type.
- **A breath is not a “no”.** One or two words on their own count when both recognisers hear them, or when one of the two is sure. “Uh” and “oh” alone are nothing. “Stop”, “wait” and “cancel” always count, sure or not.
- **With Parakeet, the first start takes a little longer.** macOS prepares it once, for about 20 seconds in the background. Until then you can already speak, with dictation alone. TinyASR is ready at once.
- **You see when it listens.** The microphone is filled and moves with the sound, and macOS shows its orange dot. If no word has come from a microphone after 8 seconds, and never has before, Volaire names it once, offers a button to the Sound settings and goes on listening. One click on the microphone switches voice off until you click it again. A sentence it cuts off does not run. Its words go into the text field, unless only a guess spoke for them.
- **It is always there.** You never have to call it up or say its name, not after an hour either. It goes on listening after a task, while you type, after Escape and in a call. It stops while the Mac is locked, its screen sleeps or another user is active, and comes back afterwards. It also comes back by itself when headphones are taken off or macOS ends the recording. To have it listen only for a while after a request, as before 0.16, switch off **More → Keep listening**.
- **It knows whom you are talking to.** You can talk to someone next to you, or have music on, and Volaire leaves that alone. There is no wake word. From the third word on, a small network on your Mac guesses within a few hundredths of a second whether words are for Volaire.
  - *Most likely yes:* in a quiet room it starts at once, usually while you are still speaking. Only harmless things can happen, such as opening or reading something. Meanwhile a second, very short request to ChatGPT gets the words, what Volaire is doing and the last sentence before, and answers yes or no. After a no, everything is taken back. With music, a video or a call, it waits for the yes, about a second.
  - *Most likely no:* nothing happens, and the words stay on the Mac. There are two exceptions. If ChatGPT has already said yes to the beginning of the same sentence, it gets the rest too. And if you say nearly the same again within half a minute, with no call and nothing playing, ChatGPT gets the second one and decides. The Mac would only make the same mistake twice. “Nearly the same” means the same words and at most two more, or a “please” or “can you”. When only two words are the same, there can be no others: “It is cancer” after “It is” stays on the Mac.
  - *Hard to say:* ChatGPT is asked first, with the words alone. Just after a task or a question from Volaire, it starts meanwhile, because then you are most likely still talking to it.
  - *While a task runs,* everything you say goes along at once in a quiet room, because any of it can be a correction. With music or a video, ChatGPT is asked first, with the words alone. The same goes if you have talked to someone else within the last minute, unless you say “Volaire”. For five minutes after a question from Volaire nothing is kept back either, because “the fifteenth” is an answer. In a call, the guess still decides.
- **In a call it listens too, and is more careful.** “Look up flights to Lisbon” works without the name. An order that could just as well be for the others, such as “go to the next page”, is a guess either way, so say the name to be sure. You can say “Volaire, next slide” in one go, or just “Volaire”, wait, and then say what you want. What you said to the others before it, up to the last pause, stays on the Mac. If you only mention Volaire, as in “I told Volaire yesterday”, that sentence and what follows it without a longer break go to ChatGPT for a check. The name covers one request, and so does **⌥⇧Space**. “Stop” by itself always counts, everywhere, and “Volaire, stop” too. What you say right after it is a new request: “Never mind, open the budget”. In a call that may just as well be for the others, so it is looked at like everything else there, unless you say the name again. The sound is cut right after the “stop”, so what was said before it in the same breath stays out of that. The “stop” needs a short pause on both sides, about a third of a second. If the Mac does not hear it, all of it is one sentence like any other. While you correct Volaire at work, a “stop” in the middle of the correction belongs to it, as in “no, the other one … stop … open the calendar”. At the end of it, it ends everything. A call is when another app uses the microphone. If you want nothing of a call checked, click the microphone off.
- **Music and videos on this Mac are taken out of the sound.** Volaire listens to what the Mac itself is playing and removes it from the microphone, on the Mac. With headphones there is nothing to remove. A radio or a television in the room cannot be removed.
- **You can say yes instead of clicking.** Under the question it says what to say. “No” or “don't” declines.

  | | In a quiet room | Other sound is on | People talk, or a call is on |
  | --- | --- | --- | --- |
  | **Everyday steps:** a message, a mail, a post, a form, an upload, a call, an invitation, deleting what can be brought back, a switch | “yes”, “sure, go ahead” | what it is, too: “yes, send it” | with the name: “Volaire, yes” |
  | **Hard to take back:** paying, giving access, deleting for good, installing, running a program | what it is, too: “yes, pay”, or “Volaire, yes” | only **⌥⇧Return** or a click | only **⌥⇧Return** or a click |

  A film says “yes” all the time, and people say it to each other. That is why it takes more words the more others can be heard. Volaire knows what your Mac plays, calls, and talk from a minute ago. A television in the room it does not know about. Every answer is also checked like any other words, whether it was for Volaire. If ChatGPT does not say so in time, what is hard to take back needs the name. The answer has to come after the question was on the screen, and be heard clearly. “Yes, but not to Bob” is no yes. It is a correction, and Volaire asks again. The words also have to fit the button: “decline” is no yes to “Accept”, “buy it” is none to “Sell”, and “save it” is none to “Don't Save”. For “Cancel order”, say “yes, cancel it”.
- **It keeps itself up to date.** Every six hours, and a minute after the start, Volaire asks GitHub for the newest release. It loads a newer one in the background and changes over once nobody has needed it for 20 minutes: nothing runs or waits for an answer, nobody speaks or writes, there is no call, and the Mac is not locked. Just before, it asks once more, in case the release has been withdrawn: always when you update by hand, and by itself when the last answer is older than ten minutes. For about three seconds two copies run, and it does not listen. Then the new one is there, without taking the keyboard. **The old one only goes when the new one says that it runs.** If that does not start, hangs while it starts, or crashes in its first three seconds, the old one goes back to its place, and that version is left alone unless you ask for it. If even that fails, Volaire tells you to load it again. After a later crash nothing comes back by itself. Only a copy with the same signature as this one, checked by Apple and made for your macOS, gets in, so permissions and sign-in stay. GitHub sees a request from “Volaire” and your internet address, but not your version, your language or anything else about your Mac. Under **More → Volaire** you can update at once or switch this off. A copy that you have built yourself does not replace itself, and neither does one that you may not change, because another user of this Mac has put it there. They show a link instead.
- **Your languages, without a setting.** Volaire listens for up to three of your macOS languages at once and takes the one that makes sense of each sentence. So you can say one thing in English and the next in Turkish. Under **More → Voice languages** you can leave one out, or load one from Apple that is marked “download”.

It does not talk back. Answers appear in the bubble.

## How it works

```text
 your words ─┐
             ▼
   picture of the whole screen ──► GPT-6.1 Terra ──► click 937,281 Full name
             ▲                                       type Deniz Işık
             │                                       press tab  …
             └── wait for the screen to settle ◄── each line runs as it arrives
```

- **One picture of everything.** Every display is captured while a request runs. Volaire's own windows are left out. The model can ask for a sharp close-up when something is too small.
- **Exact text, not only pictures.** The model can read the front window through Accessibility: whole pages and documents, including the part scrolled out of sight, form fields and calendar events. This stopped it from filling gaps with invented text. Some apps give none, such as the cells in Numbers. There it uses close-ups.
- **Several steps in one reply.** The model writes plain command lines and each one runs the moment it is complete. Filling in a form takes one or two replies instead of ten. This saves more time than anything else we tried.
- **Names as well as places.** When the model knows the exact label, it can write `click "Save Link As…"` or `menu File > Export To > PDF…`. macOS finds it when the line runs, so one reply can go on after a menu or window has opened. This is an extra: pictures and positions work as before, and apps that name nothing, such as Spotify, are used by position. If a name is missing, there twice or covered, nothing is clicked and Volaire looks again. It never answers a question that opened in the same reply, because nobody has read it yet.
- **Accessibility says what is really there.** Before a click or a key, Volaire asks macOS what is under the pointer or has the keyboard. That decides whether the step needs your yes. It also catches a click that would hit a see-through toolbar instead of the thing beneath it, a list of suggestions the browser has laid over the next field, a field that has not taken the keyboard yet, a list whose rows have changed places since the picture and an app that has stopped responding.
- **Clicks land where they should.** Many apps ignore the first click into a window that lies behind another, so Volaire brings that one window forward first. Finder ignores a double click that follows another click within half a second, so Volaire waits that moment. If files have moved since the picture, a drag by position is refused instead of taking the wrong file.
- **It looks again.** After each reply it waits until windows have finished opening and sends the new picture. A change in another window counts only after a second, because something moves on a Mac nearly all the time. If a single click changed nothing on the screen, the model is told so and can try another way. “Done” counts only after a look at the result.
- **It remembers within limits.** A long conversation is rebuilt from what was said, noted, done and read. Finished requests stay marked as finished.
- **Speech uses the same loop.** The first words already go to the model, marked as unfinished, and again when something new was named. Code, not the model, decides what may run before the sentence is over: a click only on a link whose name and address both say that it shows a page, on a link whose address always is one thing to look at, such as a chat, a video or an article, on a tab, on a row in some of Apple's apps, or on a button such as “Show more”. In mail, chats, banks, sign-ins and social sites every click waits. A second, slower recogniser corrects names and web addresses about half a second later, and the request goes out again if that changed anything. Words that turn out to be nothing are taken back, and the model is told that they do not count. The picture travels with the first words. If only a little has moved by the end of the sentence, such as a clock, Volaire sends just those places instead of the whole screen again.
- **A name you say outright needs no model.** “Open Spotify”, “go to Hacker News” and “Gemini'yi aç” are recognised on the Mac, against the apps that are installed and about sixty well-known sites. That saves the picture and the answer, which together take 2 to 5 seconds. It only happens at the start of something new, once it is clear that you mean Volaire, for apps in the usual folders and for front pages. It never happens in a sentence that writes a text for somebody. “Open the notes”, “open Slack when the build is done” and “open the GitHub page of …” can mean something else, so they go to the model as before. The model sees in the conversation what was opened and goes on from there.
- **Which switch you meant is worked out from your words alone.** When your request speaks of turning something on or off, a second request that sees nothing but your own words writes down the switch, such as “setting: Bluetooth = off”. It never sees the screen, so no page or mail can add to that. Right before the click, code reads the switch from the Mac and compares the two. If they match, you are not asked. It costs no time, because it runs while Volaire is already working.
- **It stays bounded.** After 150 replies or 30 minutes it asks whether to go on. Without a request, words go out to find out whether they are one. If the Mac wrongly takes them for one, a picture goes along. [What leaves the Mac](#what-leaves-the-mac)

The loop is in [`Sources/VolaireLive`](../Sources/VolaireLive), the connection in [`LiveClient.swift`](../Sources/VolaireTransport/LiveClient.swift), the listening in [`Sources/VolaireVoice`](../Sources/VolaireVoice) and the panel in [`LiveSession.swift`](../Sources/Volaire/LiveSession.swift).

## What it will not do

- **Serious steps need your word.** Volaire asks before it sends, deletes, buys, publishes, submits, shares, calls, uploads, installs or runs something. You can [say yes](#speaking-to-it), click or press a key. Commands that only read something run at once.

  One kind of step goes without a question: when you say “Turn off Bluetooth”, Volaire just does it. The switch must have exactly the name you said, be on, and stand in one of eleven harmless panes of System Settings, such as Bluetooth, Sound or Displays. In every other pane a switch could let an app or somebody in. That is one of the steps that are hard to take back.

  We also tried to leave out the question for messages and for files. In six rounds, reviewers who played a hostile page or simply took us at our word got a wrong message out or a wrong file into the Trash. An app does not say reliably what else lies in a draft, and code cannot know which “report” you mean, or that “leave the ones in Downloads alone” is about another folder. So these still take your yes.
- **What counts as serious** is decided in code from the control's own name, the app and the key. The model can mark a step as final, which adds a question. It can never remove one, and no timer answers for you. A page can give itself any title, so a title can only add a question. Only the site's real address can spare you one, for example so that Return in a Google document is a new line and not a message. Return in a form counts as the button it would press. No page says which one that is, so Volaire goes by the names: it takes the first button behind the field that says what it does. “Search”, “Check” or “Done” ends a form too. Behind “Add” or “Save” it looks at the next few buttons, and behind “Save draft” at all of them. When dozens of buttons say nothing of the kind, the field belongs to no form. On a page that takes money, any button counts. When the page is too slow to read, it asks. A page that puts “Search”, “OK”, “Done”, “Continue”, “Start” or “Play” in front of the button that really sends can still get past this. A button that takes money is asked about anyway, when it is one of the next 40. A name that says what somebody can or must do, such as “Users can delete their posts”, orders nothing, unless it goes on after a dash or a full stop with what the button does. Volaire still asks about short sentences without such a word, such as “Employees pay income tax”. If something else is under the pointer by the time you say yes, the step is dropped, and Volaire is told what has changed. The question names the button, the page, the file or the person the message goes to.
- **Dragging is no way around this.** Press and let go on the same button and you have clicked it. So a drag that could be a serious click, or that would choose something in a menu, is refused, and Volaire has to click, which is judged. Where it ends counts too: dropping something on the Trash, an app, the Applications folder, a chat or a list in System Settings asks first, and the question speaks of everything that is selected. Moving files, windows, cells, shapes, cards and appointments does not ask. In an app that says nothing about what it draws, the first short drag of a request does.
- **Settings stay as they are.** A setting outlives the task, so Volaire asks before it flips a switch or a check box among the settings of an app, a site or the Mac. Only a switch that you named, in a harmless pane of System Settings, goes without. We added this after a practice run switched off four options in Pages to type a text exactly. Menus, radio buttons, sliders and the text beside a check box on a page are covered only by the instructions to the model.
- **Passwords and macOS security prompts are yours.** Volaire refuses to type into a password field or touch a system prompt.
- **Only your words are instructions.** The model is told to treat everything on the screen as content. A page can still mislead a model, which is why the rule above does not depend on it. One gap remains: a page can see what is typed into it before anything is submitted. A hostile page could get the model to copy something there, and that asks for no yes.

The check reads names in English, Turkish, German, Spanish, French, Italian, Portuguese, Dutch, Russian, Chinese, Japanese, Korean and Arabic. An unlabelled icon that sends something can get past it if the model also describes it vaguely. So can a button that is named like a sentence, such as “You can now send everything”. So can Return in an order form whose field calls itself “Search”. Asking there would mean a question at every search on a page with a buy button.

## What leaves the Mac

While a request runs, ChatGPT receives pictures of **everything on all your displays**, the name of the front app and window, and your words. That includes messages and documents that happen to be open. When the model reads a window, it also receives that window's text, **including the part you have not scrolled to**: up to about 30,000 characters of a document and 9,000 of anything else. That includes private browser windows, one-time codes, text a page hides from view and the path of an open file. Text once read can be sent again with your next requests until you leave Volaire alone for ten minutes.

The text of password fields, form fields that hold a card number and password manager apps is never read. They are still **in the pictures when they are visible**, and a vault opened as a web page is read like any other page. Volaire keeps no pictures. Speech is turned into words on the Mac. The words are sent, the sound is not. While the microphone is on, that can include words that were not meant for Volaire. A guess on the Mac keeps back what is clearly talk between people, unless nearly the same, with at most two more words, is said again within half a minute while nothing plays and no call is on. What it is not sure of is sent as text, without a picture, to find out, along with the last sentence before it. If the guess had kept that last sentence back, ChatGPT only learns that something was said. Nothing else that was said to others goes along, and nothing that was said to them in a call. Just after a task or a question, words it is not sure of start work right away in a quiet room, and then a picture goes along. What follows “Volaire” or **⌥⇧Space** counts as said to it. While a task runs, and for five minutes after a question from Volaire, nothing is kept back except in a call, because all of it can be a correction or an answer. The rest of a sentence goes along as well once ChatGPT has said yes to its beginning. In a quiet room the guess can also be wrong the other way. Then Volaire starts, as with any request, and ChatGPT gets the words and a picture of the screen before the no arrives. How often that happens is in [what we measured](results.md#is-this-meant-for-me). To take music out of the microphone, Volaire also listens to what the Mac plays. That stays on the Mac and is not stored. OpenAI's own rules for ChatGPT plan data apply to what it receives. Close anything you would not want in a screenshot. A web search goes out from OpenAI, with words the model chooses. It is told to keep private things on your screen out of them. The search reads only pages that OpenAI has already collected, so a page cannot be made to receive something by looking it up.

### What stays on the Mac

Volaire keeps a short record of your last requests, so one that went wrong can be looked into: what you asked, each step with its time, what did not work, how it ended and the first 200 characters of the answer. It also notes how listening went, in numbers. The names of buttons it clicked, sites it opened and words it searched for are in it. Text it typed, read, noted or drew is not, only how long it was. Pictures and words that were not meant for it are not either. A request that mentions a password, a PIN, a login code or the like is left out.

The record is one readable file that only your user account can open: `~/Library/Application Support/Volaire/Recent requests.txt`. Entries go after three days, or when there are more than 40. It is not in backups and is never sent. **More → Recent requests** shows it, deletes it or switches it off.

## Known limits

- Voice was tested with speech files played straight into it, spoken by computer voices in English and Turkish. A real microphone in a real room has not been tried by us. How well it tells talk to others apart there is not known.
- Talk near the Mac is checked all day. The clearest part of it stays on the Mac, and the rest is sent as text to find out whether it is a request.
- A sentence that could be for either is a guess. “Is it raining outside?” in the room, or “Can you go to the second page?” in a call, may be taken for a request. Others like them may be left alone. The name settles it.
- With Bluetooth headphones, macOS lowers the sound to call quality for as long as any app listens to their microphone. Choose the Mac's own microphone in the Sound settings, or switch voice off while you listen to music.
- Which links only show something is worked out from their names and addresses. A page can still hide something behind a harmless name and a plain address. Such a click could then happen a moment before your sentence is over. What sends, deletes or buys asks in any case.
- Speech recognition mishears some names, such as “obilet.com”. The model usually works out what was meant from the screen.
- “Valet”, “Valley”, “Vale” and five more words like them pass for “Volaire” when they begin a sentence and a pause follows, or when they are all that is said. That sentence, or in the second case the next one, is then taken for a request.
- If the sound of the Mac is being listened to and somebody records the screen with their voice at the same time, that recording is not noticed as one.
- Better hearing is for English only. A Turkish sentence, or one that mixes both, is heard as well as in 0.14. Now and then a short Turkish one is taken for English and comes out as nonsense.
- It uses the real mouse and keyboard, so you cannot work on something else at the same time.
- Tried with one display, mostly in English, and on one Mac.
- Numbers and Keynote save new documents to iCloud by themselves, even when you ask for an unsaved one.
- Charts and slides are slower than typing and files, because these apps give no text to read.
- Prices and travel results are only as complete as the page it chose. For the bus it searched one side of İstanbul.
- Google Docs, Outlook, Notion and Office on the web are recognised by their address, but only in tests so far. We have not worked in them live.

## Repeat the trials

A trial build reads requests from a file and writes down every step. It stops as soon as someone touches the Mac. **Never give this build to anyone**: the record contains what was on the screen in words.

```sh
swiftc -O Scripts/LiveFixture.swift -o .build/LiveFixture
Scripts/build-app.sh --release --trial
open -n .build/test-app/Volaire.app --args --trial "$PWD/.build/plan.json"
```

[`Trial.swift`](../Sources/Volaire/Trial.swift) describes the plan file.
