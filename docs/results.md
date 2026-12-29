# What we measured

[Home](../README.md) · [Handbook](live.md)

MacBook Pro M2 Max, one 3440×1440 display, GPT-6.1 Terra in fast mode on a ChatGPT plan, 27 to 29 December 2026. A task counts as right only after we compared the result with the files, the page or the final picture. Everything spoken was a recorded computer voice, played straight into Volaire. **One Mac and few tasks: read these as first signs, not as a ranking.**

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

## What it hears

64 English sentences, about 830 words, in several accents, spoken fast, with a fan, with hiss or from far away:

| | Wrong words |
| --- | ---: |
| Dictation of macOS | 23.9% |
| Whisper medium.en, for comparison | 3.7% |
| Parakeet with the names from dictation, as in Volaire | **2.6 to 3.8%** |

Most of the gain is in poor sound. Without the recordings from far away, dictation got about 9% wrong. Turkish is read by dictation.
