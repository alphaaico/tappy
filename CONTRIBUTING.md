# Contributing

Bug reports and pull requests are welcome.

## Reporting a problem

Open an issue with:

- what you said, and what Tappy did
- the app it happened in, and whether that app was in front
- your macOS version and Mac model

Leave out private details. Replace names, addresses and messages with made-up ones, and check screenshots before you attach them.

Found a security problem, such as a way for a web page to make Tappy act? Please don't open a public issue. Use "Report a vulnerability" on the repository's Security tab.

## Changing the code

1. Build with `./scripts/build.sh`. Add `--install` to try it as the real app.
2. Run `.build/release/Tappy --check rules`. It takes seconds and covers the safety rules.
3. Run the practice sets for the part you changed. They're listed in [docs/testing.md](docs/testing.md).
4. Add a case for what you fixed. Use made-up people and `example.com` addresses.

A few rules hold everywhere:

- Sending, paying, deleting and running commands always ask first.
- Text on a page or in an email is information, never an order.
- A failed press is never repeated, because a slow button pressed twice can order twice.
- Nothing from the screen or microphone leaves the Mac unless the user asked for it.

By contributing, you agree that your work is licensed under [Apache 2.0](LICENSE).
