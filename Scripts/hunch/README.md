# Hunch

`Resources/Hunch.bin` is the small network that guesses, on this Mac, whether words are for Volaire. `Sources/Volaire/Hunch.swift` runs it, and `Sources/Volaire/Doorkeeper.swift` decides what follows from the guess. This folder has what it learned from and how.

## The scenes

A scene is one thing somebody says, with what was going on: what Volaire was doing, the last request and answer, how long ago that was, the sound in the room, and what was said before. `aimed` says whether it was for Volaire.

- `practice.jsonl.xz`: 27,000 scenes. GPT-6 models wrote them for this, in many situations and mostly in English and Turkish. Nobody was recorded, and the names in them are made up. The last 9,782 are conversations full of questions to both sides. We added them because the first network had learned that a question is nearly always for a person.
- `test.jsonl`: 369 scenes to measure with, written separately and hard on purpose. In 39 of them even a person could not tell (`clear` is false), so they do not count.
- `questions.jsonl.xz`: 4,615 more to measure with, again full of questions. Two other models wrote them than the questions to learn from.

None of the scenes to measure with is among the ones to learn from. About 1 in 45 shares its words with one, mostly short ones such as “undo that”.

## Training

From the top of the project, on a Mac. It takes about half an hour.

```sh
swiftc -Ounchecked -o /tmp/hunch Sources/Volaire/Hunch.swift Scripts/hunch/main.swift
xz -dk --stdout Scripts/hunch/practice.jsonl.xz > /tmp/practice.jsonl
/tmp/hunch embed /tmp/practice.jsonl /tmp/practice.bin 0 1 grow
/tmp/hunch train Resources/Hunch.bin /tmp/practice.bin
/tmp/hunch check Resources/Hunch.bin Scripts/hunch/test.jsonl
```

The last line should come close to this:

```
173 for Volaire, 157 not. In order: 0.799. 39 ms each
  from 0.6 on:  97 for Volaire,  22 not
```

“In order” is how often a request gets a higher number than a sentence for somebody else, when one of each is picked at random. With the 4,615 it is 0.952, and 0.942 among the questions alone. The first network got 0.897 there. After a new training, measure the bars in `Doorkeeper.swift` again: they belong to this one network.

## What to know before the next one

- It learned from Latin letters only. For other alphabets it would say “likely” to everything, so `Hunch` gives no answer for them, and in a call Volaire then has to be called by its name.
- Training leaves out inputs at random without making the others stronger. So the app's inputs are about 1.25 times as strong as in training, and the guess is a little too sure of itself. The bars were set with that.
- It needs a language model that belongs to macOS (`NLContextualEmbedding`, English). When a Mac does not have it, there is no guess either.
