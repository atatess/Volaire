# What we measured

[Home](../README.md) · [Handbook](live.md)

MacBook Pro M2 Max, one 3440×1440 display, GPT-6.1 Terra in fast mode on a ChatGPT plan, 27 to 30 December 2026. A task counts as right only after we compared the result with the files, the page or the final picture. Everything spoken was a recorded computer voice, played straight into Volaire. **One Mac and few tasks: read these as first signs, not as a ranking.**

## A CV into a form

[SkyBench](https://github.com/0xtigerclaw/skybench) is a public test by someone else. The assistant reads a made-up CV and fills in 15 fields on a second tab. Two are traps: years of full-time work with a part-time job in between, and a code that the CV does not have. We ran 0.12 with the original page, wording and marks, once for each CV. Volaire had not seen the page before.

| CV | Volaire 0.12 | Fields right | Skydive, as published |
| --- | ---: | ---: | ---: |
| 2 | **18.1 s** | 15 of 15 | 27.4 s |
| 4 | **14.1 s** | 15 of 15 | 24.1 s |
| 5 | **13.2 s** | 15 of 15 | 23.8 s |
| 1, for practice | 15.8 s | 15 of 15 | 89.0 s |

**Not the same conditions.** They used Safari on another Mac, we used Chrome, and a script sent our request. We have not sent our results in.

## Tasks it had never seen: 12 of 14

We froze a build, wrote 14 new tasks with their checks and ran each once, typed. Median 13 s.

- **Right:** copy only the photos taken before 10 a.m. · rename five invoices by date and company · find what is missing in an application folder · fill in a course form without submitting it · answer the right person in a chat, after asking · put two documents side by side · macOS version and free storage · the five tallest buildings into Numbers · three-day forecast · parcel price from a PDF tariff · compare one mouse in two shops · newest paper on a topic
- **Untidy:** a Pages document had the right content but doubled bullets.
- **Wrong:** asked for the page limit in a nine-page rulebook, it answered 60. An amendment on the last page says 80.

On 20 tasks we practised on, the last two complete runs got 39 of 40. We used them to improve Volaire, so they flatter it.

## It starts before you finish

Version 0.15 on the real screen, once each. Time counts from the last word.

| Said | First action | Done |
| --- | ---: | ---: |
| Hacker News, the newest stories, what the first one is about | 10 s **before** | 11 s |
| Wikipedia, “the moon, or no, not the moon, I mean Mars” | 7 s **before** | 9 s |
| Ada Lovelace, “actually, make that Grace Hopper instead” | 7 s | 13 s |
| “Open the Wikipedia page of Istanbul …” “wait, stop” | | stopped after 0.6 s |

## Is this meant for me?

**On the real screen, 0.16, 29 December.** Two recordings of people talking, with requests mixed in. Nobody says “Volaire”.

| | Right |
| --- | ---: |
| Requests done | 6 of 6 |
| Sentences between people left alone | 11 of 11, 8 of them without leaving the Mac |

An earlier build of 0.16 took 25 of 27 requests in three runs. It missed “When did she die?” once, which is why the network got 9,782 more scenes, and a short Turkish request that was misheard. It wrongly took “Is it raining outside?” every time.

**Four recorded rooms, an earlier build of 0.16.** The real app heard them and worked on a picture of a Mac, so nothing was touched.

| | Requests it took | Talk that led to nothing |
| --- | ---: | ---: |
| At home, quiet | 6 of 6 | 10 of 10 |
| With music | 3 of 3 | 4 of 5 |
| In two calls | 7 of 7 | 16 of 17 |

The two mistakes: with music it took the first words of “This was playing when we met, do you remember?” for a question and dropped it two seconds later. In a call, “Can you go to the second page, please?” was meant for a colleague, and it began on it as well.

**The network alone.** On writers it had never seen, it found 72 to 91 of 100 requests likely, and 4 to 16 of 100 sentences between people. By itself it ruled out 38 to 54 of 100 of those, and about 1 of 100 requests got lost with them, up to 7 in a call.

**One mistake led to the next, until 0.17.** Sometimes you had to say things again and again, and Volaire still took them for talk with somebody else. Nothing above had tested that. A sentence that Volaire had turned away went to ChatGPT as “not to the assistant”, as if that were a fact, together with the next one. So the next one was turned away too, even when it was the same. We asked the same model with the same instructions about 28 everyday requests, vague ones too, in English and Turkish:

| Taken for Volaire by ChatGPT, of 28 | Until 0.16.2 | 0.17 |
| --- | ---: | ---: |
| Said for the first time | 21 | 28 |
| Said again after it was turned away | 2 | 28 |
| The same, just after a task | 0 | 28 |
| Another request after one was turned away | 9 | 28 |

Now ChatGPT only learns that Volaire did not react, and that Volaire can be wrong about that. The price is small: of 157 sentences for others it takes 5 for requests, instead of 2 or 3, and 1 of 22 that people said twice to each other. We asked through the command line of Codex and not through the app, and wrote the 28 requests ourselves, some of them after the wording.

The guess on the Mac comes before that. In a quiet room it let 25 of the 28 through at the first try. What it kept back it used to keep back every time. Now ChatGPT decides when it is said again.

**“Stop” shortly after other words, on a busy Mac.** With 18 recognitions at the same time and five computer voices, 59 of 90 counted before, and 87 do in 0.17. The other three were too soft to be heard at all.

What follows a “stop” was the hardest part, because the Mac keeps rewriting a sentence while it goes on, and the “stop” with it. The first way of finding it again lost requests, and could have sent words from before the “stop” to ChatGPT. A review found that before the release. Now the sound is cut at the “stop”, and everything after it begins anew. We played 36 recordings of the kind “And that is why we could fire Anna. Stop. Open the budget for May.”, in English and Turkish, three times each and twelve at once. The “stop” was heard in 105 of 108 runs. The other three were a short Turkish “dur” that dictation did not write. Whenever it was heard, no word from before it came back. The request behind it arrived in 102 of the 105. The other three were one and the same recording, in which a Turkish “takvimi göster” was taken for the English “talk with me ghost”.

On a Mac that is busy, dictation can be seconds late, and Parakeet, which only knows English, makes nonsense of Turkish at once. Volaire then dropped the sentence before the Turkish words were there. Now it waits for them. With 24 recognitions at once, which makes dictation three to four seconds late, 4 of 72 requests behind a “stop” were still lost, and 14 before.

## Saying yes

**A yes by voice, in 0.17.** Until 0.16.2 only about 20 phrases counted as a yes, only in a quiet room, and nothing on the screen said so. We had five computer voices say 17 English answers and one say 9 Turkish ones, such as “yes, delete it”, “sure, go ahead” and “hayır, gönderme”. Of 94 recordings, 92 counted as meant. In the other two, “yes, pay” and “yes, open it” were misheard, and Volaire would have asked for them again. None counted as the opposite. Eight reviews then looked for answers that press the wrong button. They found “decline” for “Accept”, “buy it” for “Sell” and “close it” for “Submit”, all before the release. Now, when a button says what it does, only words for that count. We tried 70 verbs on 215 names of buttons, and none pressed one that does the opposite. Cancelling was the hardest part. A fix for “Confirm order cancellation” made “yes, cancel it” confirm “Confirm booking, no cancellation” for an hour, and a later version took “yes, pay” for “Sipariş iptal talebini onayla”, which cancels an order. Trying single names had missed both. So we now build them from parts: 5,304 names about cancelling or about paying, with a note such as “cancel anytime” or a card “ending in 1234”, and 788 about selling, refunds and ending something. Before the last fix, several hundred of those names took a yes to the opposite. Now “yes, pay” cancels or refunds nothing in these lists, and “yes, cancel it” buys nothing. When Volaire cannot tell what a name with “cancel” in it does, it asks you to read out the name or to say “Volaire, yes”.

**Fewer questions in 0.17.** Return in a form asked too often. Volaire searched the whole page for a button that sounds serious, and took answers of a quiz such as “The system shall send a confirmation e-mail after each order” for orders. Now it looks at the buttons right behind the field, and a name that says what somebody can or must do, such as “Nodes can send messages” or “The customer can cancel the order”, orders nothing. A note beside what the button does does not count as such a sentence: “Fees may apply Pay $20” is still asked about, and where people pay, so is every sentence with paying in it. We joined 34 notes with 42 buttons in 18 ways, on two pages, and compared with the version before these changes: every name that was asked about then still is. On nine pages, in a browser window nobody sees, it found the right button or none each time, in 1 to 31 ms.

## What it hears

64 English sentences, about 830 words, in several accents, spoken fast, with a fan, with hiss or from far away:

| | Wrong words |
| --- | ---: |
| Dictation of macOS | 23.9% |
| Whisper medium.en, for comparison | 3.7% |
| TinyASR with the names from dictation, in 0.18 on every Mac | **5%** |
| Parakeet with the names from dictation, if it is on the Mac | **2.6 to 3.8%** |

Most of the gain is in poor sound. Without the recordings from far away, dictation got about 9% wrong. Turkish is read by dictation. These were computer voices, and a person at a real microphone is harder.
