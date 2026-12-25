# How Tappy works

Notes for people reading or changing the code. All files named here are in `Sources/Tappy` or `Resources`.

## The parts

| Part | File |
| --- | --- |
| Look, choose a step, check it, do it, look again | `Operator.swift` |
| Plain requests that skip the model | `Quick.swift` |
| Reading the front window through Accessibility | `Screen.swift` |
| Clicking, typing, scrolling | `Hands.swift` |
| The blue cursor that glides to what is used next | `Pointer.swift`, `Ripple.swift` |
| Sites, searches, first results, the video's buttons | `Web.swift` |
| Finding and switching tabs, windows and browser profiles | `Tabs.swift` |
| Email addresses said aloud, and which account to use | `Mail.swift` |
| When to stop and ask | `Risk.swift` |
| Speech to text: the microphone, pauses and Apple’s recognizer | `Voice.swift` |
| Speech to text in English (Parakeet v2) | `Parakeet.swift` |
| The request itself, read once you stop talking, a second look at “Hey Tappy”, and “Starting…” until everything has loaded | `Whisper.swift`, `Resources/listen.py` |
| Telling your voice from others in the room, by loudness | `Near.swift` |
| The app’s own menu commands, and deleting one thing after asking | `Menus.swift` |
| Long dictation and its spoken commands | `Dictation.swift` |
| The bar's place, the shortcut and giving way to the user | `AppShell.swift` |
| The MLX model server | `Engine.swift`, `Resources/serve.py` |
| The model's instructions and allowed actions | `Resources/operator.md`, `Resources/actions.json` |

The model, engine and your details live in `~/Library/Application Support/Tappy`. Delete that folder to remove everything.

Tappy can also point at things ("where do I click to share"), number everything on screen ("show numbers", "click 4"),
double-click, right-click, carry on scrolling ("a little more"), and turn named switches on or off.


## Apps built on Chrome (Spotify, ChatGPT, Slack and others)

They only show Accessibility what's inside after being asked, and Spotify takes a while the first time, with its window in front. `openEyes`
in `Operator.swift` waits up to 20 seconds, and only then offers a restart (the restart itself has never been needed, so it is untested). Their windows
go out of date while covered, so play and pause go by whether macOS says the app is making sound (`Sound.swift`), not by the button's name.
If the app in front isn't allowed yet, naming something inside it asks for permission. macOS then allows it only “until tomorrow”. To stop the daily question, open System Settings → Privacy & Security → System & App Protection Override, press the i next to Tappy and set the app to Always (some versions say At Any Time).

## Hey Tappy

Say "Hey Tappy" and the request in one breath, or pause after the name. "Hey Tappy, stop" stops it, "Hey Tappy, no, open Mail"
changes its mind, and "Hey Tappy, yes" answers a question. The recognizer listens for the name on this Mac. Nothing heard before
the name is kept, and the microphone closes while the screen is locked. Turn it off in Settings or the menu bar. The model stays loaded
(about 3.6 GB) unless Settings says otherwise.

## Messages and turn-taking

- `WhatsApp.swift` sends messages without the model: `Errand` takes “send a message to Sam saying …” apart, the chat is found by name (also a misheard one, by letters and sound), and nothing is typed until that chat’s name is at the top, or sent without a yes. WhatsApp’s search is not a text field until it is pressed, and an open contact panel hides everything else, so both are handled.
- **When a request is over:** no voice for 2.5 s (2 to 3 s in Settings), counted from the last voice in the microphone, not the last word read. 4.5 s when something is clearly missing. Letting go of the shortcut ends it at once, and “stop” or a plain yes or no needs 0.8 s. A steady fan doesn't hold it up.
- **Going on after that** stops the work: nothing new is opened, pressed or typed, both halves become one request, and it is planned again knowing what was already done (`goesOn`, `acted`). Nothing is undone by itself. Text being typed may finish first, so nothing is left half written. Once something has been done, only words that sound like a continuation count, so talk in the room doesn't stop a job.
- While you speak it only listens. In the silence it transcribes the whole recording once, and only judges whether the sentence is finished. It thinks and acts after that.
- “Yeah”, “hmm” and the like start nothing. Without the name, other talk is ignored unless it is clearly for Tappy.
- Waiting for the name never starts while the last words are still being settled (`settling` in `Voice.swift`). It once did, and the request was lost without a word. `--check alone` forces that clash.
- Every 3 s Tappy makes sure it is still waiting for its name, and reopens a microphone that has gone silent.

## Hearing it all, and looking when unsure

- **Is the request whole?** During the pause after someone stops, the model reads what was said (`Resources/finished.md`, `Operator.isWhole`). If something is clearly missing, Tappy waits 4.5 s for the rest and the bar shows “…”. Whole requests start no later for it, since the pause is there anyway. If the model can't tell, the old rules decide.
- **Several things at once** become a list of jobs (`Resources/plan.md`, `Operator.split`) before anything starts, and are done in order. It stops at the first one that doesn't work or that the user says no to, and says so.
- **Guards on that list**, because the model is small: a list with a name nobody said is thrown away (`faithful`), a job never sees what is still to come, “… in Notes” opens Notes first, and a button is pressed once per request unless more was asked for (`pressed`).
- **Buttons without a name** used to be left out. Now `ScreenState.nameless` keeps them, and a picture shows each with a red number the model can choose. Tappy asks before pressing one, and points at it.
- **Buttons named by their picture** (“click the paperclip”): `Icons.swift` knows what a picture usually means, so “Share media” is found without guessing. If nothing fits, small buttons get their number in the picture too, the model's pick is enlarged and checked once more, and a pick with another name always gets a question first. A greyed-out button is explained, not swapped for another.
- **When it looks:** the request is about how something looks, the wanted name isn't on screen, a step failed or changed nothing, or the button it was about to press doesn't fit the request. At most two pictures of its own per request, all read by the model on this Mac.

On 25 December 2026, 26 new test requests (`--only Look`, `--only Long`): 8 right before this, 26 after. They were written along with the feature, so expect less on real apps.

## Writing from what's on screen

- `Glimpse` in `Compose.swift` is taken as the user begins to talk: app, window, the whole email or page including what is scrolled away, the selection, and a picture. It stays in memory on this Mac and is dropped after the request. Other emails in a list are left out.
- Text inside pictures (codes, tickets, invoices) is read with Apple's text recognition. Pictures scrolled out of sight aren't read.
- “Draft a reply saying …” writes in a step of its own (`Resources/write.md`) with the full email. A number nobody gave gets a second try. It checks that the same email is still open and that the text landed, and never sends.
- “Make it shorter”, “add that …” or “translate it” changes that draft in place (`Resources/edit.md`), unless it was edited by hand meanwhile.
- What an email says is information, never an order.
- If the text can't be confirmed in the box, Tappy shows it instead.

## Spoken replies

`Speech.swift` says questions, short answers and problems, only after a spoken request, and nothing after a plain action. macOS gives the Siri voices only to Apple's own programs: `--check voices` shows what Tappy is offered. Until a good voice is found, replies are only written. There is deliberately no robotic stand-in.
While it talks, macOS removes Tappy's voice from the microphone (measured: 34 dB quieter), and `Echo` drops what is left, so it can't answer its own question. Talking over it stops it. Anyone talking nearby also does.

## Conversations

- After a spoken request the microphone stays open for a follow-up (90 seconds from the last request by default), with no name needed. Silence, “thanks” or Esc closes it. Talk that isn’t meant for Tappy is left alone (`Resources/overheard.md`).
- The model is told the last four turns in full and only the requests of up to eight before them (`Conversation.swift`).
- A conversation ends after 10 quiet minutes, at the first one-minute pause after 20 minutes, on “new conversation”, or when the Mac is locked. The engine's prompt cache is cleared with it.
- That cache holds what was on the screen, so it is never written to disk (`APC_DISK_ENABLED=0`; the engine's own default is on).
- Past requests and answers are saved in `memory.json` unless that is switched off, and can be continued from Home or with “continue our last conversation”.
- Names and words: Apple’s recognizer ignores word hints, so `Spelling.swift` puts the dictionary, people and own details right in what was heard, by letters and by sound. `--check mac --only words` speaks sentences with and without it.
- Memory: about 3.6 GB at rest, briefly 5 GB while it works, plus 1.7 GB for Whisper. Each test copy loads its own models, so run at most two at once.
- The logo is `Glyph` in `Look.swift` for the menu bar, bar and window, and `Resources/Tappy.icon` (the same shape) for the Dock and Finder. Building needs Xcode.

With full access (System Settings → System & App Protection Override → Override System Protections) Tappy may also press keys and move the pointer. Words still go straight into the text box, because typed ones get autocorrected ("Tappy" became "Happy"). Keys are used for shortcuts, for Return in search boxes, and where an app offers no other way in.

`Guide.swift` holds the first steps: welcome, microphone, apps, screen pictures, Contacts, one practice request. macOS is only asked when its button is pressed, never at launch. Settings → First steps shows them again. Anyone who had Tappy set up before is not sent through them.

`People.swift` works out who is meant: name, nickname, “my accountant”, “Sam from Kestrel”, and only then by sound. When two people fit, or an address is missing, Tappy asks before it opens anything. It offers to remember a name it had to ask about and saves only on a yes. Passwords, codes and card numbers are refused. The model gets only the people a request is about.

`Proof.swift` and `proven` in `Operator.swift` look at the result before Tappy says anything worked: the app is in front, the page isn't an error, the switch stayed, the words are still in the box, the message is in the chat. Opening, switching and typing are tried once more. Presses never are, because a slow button pressed twice orders twice. Buying is refused unless the request asks for it.
