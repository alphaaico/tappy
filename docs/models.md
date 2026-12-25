# Why these models

## The model

Tappy uses Qwen3.5 4B (4-bit, MLX). `evals/exam.py` compared seven models on 24 December 2026, on an Apple M5 with 32 GB:

| Model | Decisions, first round (68) | Decisions, final round (93) | Right spot in a picture (18) | Memory |
| --- | --- | --- | --- | --- |
| **Qwen3.5 4B** | 59 | **86** | 13 | 4.2 GB |
| Holo 3.1 4B | 56 | 82 | **18** | 4.2 GB |
| Qwen3.5 9B | 60 | – | 13 | 7.0 GB |
| Holo 3.1 9B | 60 of 71 (newer set) | – | 17 | 6.9 GB |
| Gemma 4 E4B | 49 | – | 5 | 6.5 GB |
| Qwen3-VL 4B | 40 | – | 2 | 3.9 GB |
| Qwen3.5 2B | 33 | – | 2 | 2.8 GB |
| LFM2.5-VL 3B | 28 | – | 0 | 3.3 GB |

On a quiet Mac the winner takes about 0.6 s for a simple step, 2 to 3 s to fill a form and 1.4 s to look at a picture. The final round follows the app's own loop, so harmless detours count as right. The instructions were adjusted using 71 of its 93 cases; the other 22 (`cases_final.py`) were unseen, and there the 4B got 20 and Holo 19.

On 25 December 2026 the bigger models did whole tasks in the test apps, through the app itself:

| Model | Tasks right (88) | Middle time per task, two larger sets | Slowest |
| --- | --- | --- | --- |
| **Qwen3.5 4B** | **84** | 3.3 and 4.3 s | 8.9 s |
| Qwen3.5 9B | 83 | 6.0 and 6.7 s | 43.3 s |
| Holo 3.1 9B (shrunk to 4 bits here) | 79 | 6.2 and 7.0 s | 44.8 s |

Each ran once, so a difference of one or two tasks means nothing. The time does. To try them again, put the model in the `models` folder and add `-model bigger` or `-model holo` to a check.

Holo is the one to try if picture clicking ever matters more: change `LocalModel.chosen` in `Engine.swift`.

The idea of a small voice bar and asking before costly steps came from studying [Opensky](https://github.com/saadkamal/opensky) (MIT). Tappy shares no code with it.

## Speech to text

English uses NVIDIA's Parakeet v2 (450 MB, downloaded once, credit in `Resources/Credits.txt`) through FluidAudio, on the Neural Engine. It reads whole
recordings, so `Follower` reads the last few seconds again as more is said. Apple's recognizer is used for other languages, until Parakeet
has loaded, and when chosen in Settings.

The pause was 0.8 s at first, which cut people off, and is 2.5 s now (see above): 20 of 20 requests with a pause stay whole, and Tappy begins 2.5 s after the last word. Measured before that change, on 25 December 2026 with
computer voices, not a person:

| | Parakeet, 0.8 s | Apple, 1.3 s (before) |
| --- | --- | --- |
| Requests with a pause in the middle, whole | 15 of 20 | 11 of 20 |
| Waiting for the name while someone talks | 9% of a core | 1.4% in Tappy, plus Apple’s own process |
| Waiting in a quiet room | 0.5% | 0.5% |

Before names are put right, both get about the same number of words wrong (35 and 29 of 465). Parakeet spells “Tappy” better, Apple “WhatsApp” and “ChatGPT”.
`Spelling.apps` fixes those. Known limit: longer silence after something that sounds complete ends the request, but going on still joins it.

### Whisper, for the name

Parakeet writes “Hey Tappy” in many ways, depending on the voice: “Hit happy”, “Ate happy”, “He type in”. In a test with one person's 25 recordings it
missed the name in 5 of 22. So when the first words come near the name, or a request has nothing in front, Whisper large v3 turbo (1.6 GB) reads
the same second or two and decides. It is given a few names to expect, but never “Hey Tappy” itself: with that it heard the name in 3 of 32 clips that don't have it.

| | Name heard, of 22 | Woken by 32 clips without it |
| --- | --- | --- |
| Parakeet and the first spelling rules | 17 | not measured |
| With Whisper, same rules | 21 | not measured |
| With Whisper and more rules (now) | 21 | 0 |

### Whisper, for the request

While you speak, Parakeet's words are only a preview. When you stop, Whisper reads the whole recording once, and that text is what Tappy acts on.
`Near.swift` first silences everything much softer than the voice that said the name. Same 25 recordings, played with a news reader mixed in behind them:

| Requests with every word right, of 25 | Parakeet (before) | Whisper with only the near voice (now) |
|---|---|---|
| Quiet room | 20 | 23 |
| Someone 24 dB softer | 4 | 20 |
| Someone 18 dB softer | 3 | 20 |
| Someone 12 dB softer | 0 | 20 |

The other voice was a computer voice mixed in afterwards, not a real room, and one person's recordings are a small test.