<p align="center"><img src="docs/images/icon.png" width="112" alt="Tappy logo"></p>

<h1 align="center">Tappy</h1>

<p align="center">Say it, and your Mac does it. A free, open source voice operator by Alpha AI Research.</p>

<p align="center"><img src="docs/images/home.png" width="720" alt="Tappy's home page, with the Hey Tappy panel and four examples to try"></p>

Say "Hey Tappy", or press ⌃ Space in any app, and ask for what you want. Tappy opens the app, presses the buttons and types the words. The AI model and the speech recognition run on your Mac, so there is no account, no API key and no usage allowance. It works alongside the AI agents you already use, without using up their allowances.

## What you can ask

- "Open Notes and write a packing list"
- "Tell Priya on WhatsApp I'm on my way"
- "Email Sam that the draft is ready"
- "Fill this form for me"
- "Open Spotify and play my liked songs"
- "Ask ChatGPT to plan a weekend in Goa"
- "What is this page about?"
- "Draft a reply saying I agree", then "make it shorter"
- "Start dictation", for as long as you like

You say the name once. After that, keep talking until you've been quiet for 90 seconds.

## It asks before anything that matters

<p align="center"><img src="docs/images/bar-asks.png" width="520" alt="Tappy's bar asking whether to send a message to Priya Nair, with Don't send and Send buttons"></p>

- Tappy asks before it sends, pays, deletes, runs a command or agrees to terms.
- Payments and deletions need a real click. A voice in a video can't approve them.
- It won't fill in passwords, card numbers or one-time codes.
- It looks at the result before it says something worked, and tells you when it didn't.
- Press Esc to stop. If you start typing, Tappy stops typing.

## What you need

- A Mac with Apple silicon
- macOS 26 or later
- About 7 GB of free disk space
- 16 GB of memory or more is recommended. Tappy uses about 5.6 GB while its models are loaded. It has only been tested on an M5 with 32 GB.
- [Xcode](https://apps.apple.com/app/xcode/id497799835) from the App Store. The Command Line Tools alone aren't enough. Open it once after installing.
- [uv](https://docs.astral.sh/uv/), which sets up the model engine: `brew install uv`

There is no ready-made download. You build Tappy on your own Mac, which takes a few minutes.

## Install

```bash
git clone https://github.com/alphaaico/tappy.git
```

```bash
cd tappy && ./scripts/build.sh --install
```

```bash
open /Applications/Tappy.app
```

The first start walks you through the permissions and downloads about 5.6 GB, once: the model (3 GB), its engine, and speech recognition (Parakeet, 0.45 GB, and Whisper, 1.6 GB).

To update, quit Tappy, then run `git pull` and `./scripts/build.sh --install` again. The install step replaces `/Applications/Tappy.app` and leaves your details alone.

### Keep your permissions after a rebuild

macOS ties permissions to the app's signature. If Xcode has an Apple Development certificate, the build script uses it and your permissions stay. Without one, macOS asks for them again after every rebuild.

A free Apple Account is enough. In Xcode, open Settings → Accounts, add your account, choose Manage Certificates, press + and pick Apple Development.

## Permissions

<p align="center"><img src="docs/images/permissions.png" width="640" alt="The step where Tappy asks to use your apps, with two choices"></p>

| Permission | Why | Needed? |
| --- | --- | --- |
| Microphone | To hear you | No, you can type instead |
| Using your apps | To press buttons and type | Yes, for most requests |
| Screen pictures | For buttons that are only a picture, with no name | Optional |
| Contacts | So "message Priya" finds the right number | Optional |

For using your apps, macOS gives you two choices under System Settings → Privacy & Security → System & App Protection Override:

- **Choose Apps** lets Tappy use only the apps you add. Set each one to Always, or macOS asks again every day. This is the safer choice.
- **Override System Protections** lets Tappy use every app without more questions. That includes banking apps and password managers, so choose it only if you're comfortable with that.

You can change either one at any time in the same place.

## Privacy

- Your voice, your screen and your requests are processed on your Mac. Sound is never saved, and nothing heard before the name is kept.
- Your details, people and past requests are in one file on your Mac, which you can edit or clear in the app.
- Tappy has no analytics and no server of its own.
- Something leaves your Mac only when that's what you asked for: a web search, an email, a message, a page, or a question for a chatbot. The first start downloads the model and speech recognition.
- To remove everything, delete `/Applications/Tappy.app` and `~/Library/Application Support/Tappy`.

## Known limits

Tappy uses a small model so that it can run on your Mac. It makes mistakes, so check anything important.

- It often gets comparisons wrong, such as "which is the cheapest".
- If something you name doesn't exist, it may pick something similar, such as another playlist.
- Simple requests take a second or two. Several things at once can take 10 seconds or more.
- "Hey Tappy" and speech recognition work best in English.
- Other people talking nearby can end up in your request.
- It answers in writing, not aloud.
- Real apps change. It has been tried in WhatsApp, Mail, Gmail, Zoho Mail, OneNote, VS Code, TextEdit, Safari, Firefox, Chrome, YouTube, Spotify and ChatGPT. Others may work less well.

## Learn more and take part

- [How it works](docs/how-it-works.md)
- [Testing](docs/testing.md)
- [Why these models](docs/models.md)
- [Contributing](CONTRIBUTING.md)

## Licence

[Apache 2.0](LICENSE). The licence covers the code, not the Tappy and Alpha AI Research names and logos. The models and libraries Tappy uses are credited in [Credits.txt](Resources/Credits.txt).

The idea of a small voice bar that asks before costly steps came from studying [Opensky](https://github.com/saadkamal/opensky). Tappy shares no code with it.
