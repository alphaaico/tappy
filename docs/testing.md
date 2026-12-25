# Testing

Tappy tests itself. Most checks use small stand-in apps with made-up people, so they touch nothing of yours. The ones that use real apps say so.

Run the checks from `dist/Tappy.app/Contents/MacOS/Tappy`, outside this folder, before giving the app to anyone: the project build falls back to `./Resources` and hides a file missing from the app. The build stops if one is missing. Only `rules` needs this folder.

```bash
.build/release/Tappy --check rules    # safety rules and instant commands
.build/release/Tappy --check speech   # speech to text
.build/release/Tappy --check alone    # only the name is said: it wakes, waits and starts nothing
.build/release/Tappy --check pauses   # is anyone cut short, and how soon Tappy begins
.build/release/Tappy --check compare  # 50 everyday requests, word by word
.build/release/Tappy --check standby  # what waiting for the name costs
# Add “-ears apple” to any speech check to try Apple’s recognizer instead.
.build/release/Tappy --check form     # fills a real test form with the model
.build/release/Tappy --check dictation  # a minute and a half of speech
# 66 everyday requests on a small stand-in Mac, plus stopping, changing your mind and dictation:
.build/release/Tappy --check mac --part 1/2            # and 2/2 at the same time; --fresh for the second set
.build/release/Tappy --check mac --only Picture        # also with --fresh
.build/release/Tappy --check mac --only Real           # requests that once failed for a user
.build/release/Tappy --check finished # is the request whole, and is it split rightly
.build/release/Tappy --check mac --only Look           # buttons that are only pictures; also Long, for several things at once
.build/release/Tappy --check mac --only Chats          # WhatsApp messages
.build/release/Tappy --check mac --only Reply          # replies to short and long emails, and ones with pictures
.build/release/Tappy --check echo     # its own voice isn't taken for the user
.build/release/Tappy --check aloud -voice com.apple.voice.compact.en-US.Samantha  # the same through the real speaker and microphone
# The picture step in a real, open app. It says what it would do and does none of it:
open -n -W --stdout /tmp/tappy-looks.txt /Applications/Tappy.app --args --check looks --app net.whatsapp.WhatsApp --say "click the camera icon"
# Real tasks in real, open apps (TextEdit, VSCode, Safari, Firefox, YouTube, Tabs, Gmail, Zoho, OneNote).
# It says no to every question. Send1–Send4 send one test email each, only to the addresses in -testTo:
open -n -W --stdout /tmp/tappy-real.txt /Applications/Tappy.app --args --check real --only TextEdit
# Phrases from the speakers into the real microphone. Quit Tappy first, or it acts on them; “--quiet” for soft ones.
# Its first line must say “ears: Parakeet”. “--check start” times the same without sound:
open -n -W --stdout /tmp/tappy-mic.txt /Applications/Tappy.app --args --check mic
# Finds chats by full, first and misheard names in the real WhatsApp. Opens and sends nothing, prints no names; “--more” for 21 names:
open -n -W --stdout /tmp/tappy-contacts.txt /Applications/Tappy.app --args --check contacts
.build/release/Tappy --check guide    # the first steps, with their real buttons; “--pictures FOLDER” to look at them
.build/release/Tappy --check people   # the People list; “--check mac --only People” (also People+ and People?) runs requests with made-up people
.build/release/Tappy --check mac --only Fails   # apps that fail silently; “Works” is the same with nothing broken, “Hiccup” fails once
.build/release/Tappy --check pointer  # its cursor; add “-pointerAlways YES” to any mac check to see it there too
.build/release/Tappy --check voices   # voices macOS offers this app
.build/release/Tappy --check mac --only behaviour
# With a real microphone: open Tappy with “--args -trace YES” to see what it hears and does.
.build/release/Tappy --check wake --part main          # "Hey Tappy" in many voices; also --part talk and --part others
# Your own voice: record 25 phrases, then see what Tappy makes of them. Carries nothing out. The recordings stay in
# ~/Library/Application Support/Tappy/voice-test/clips until you delete them on that page.
open -n /Applications/Tappy.app --args --voice-test
.build/release/Tappy --check voicetest --out /tmp/voice.json   # scripts/compare-voices.py sets Whisper beside it
.build/release/Tappy --check mac --only voice          # spoken requests from start to finish
# In real apps (Calculator, TextEdit, Safari), with the installed app's permissions:
open -n -W --stdout /tmp/tappy-apps.txt /Applications/Tappy.app --args --check apps
# One request in a real, open app. It really does it, and says no to every question:
open -n -W --stdout /tmp/tappy-do.txt /Applications/Tappy.app --args --check do --app Spotify --player --say "pause the music"
# What Tappy sees in an app:
open -n -W --stdout /tmp/tappy-see.txt /Applications/Tappy.app --args --check see --app Spotify
```
