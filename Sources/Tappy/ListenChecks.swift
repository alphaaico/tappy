import Foundation

/// `Tappy --check finished`: does Tappy know when a request is whole, and does
/// it split long ones rightly? None of these are in the instructions.
@MainActor
enum ListenChecks {
    private static let whole = [
        "open the calendar", "play some jazz on Spotify", "message Anaya that the parcel has arrived", "what's the weather like in Mumbai", "send an email to Rohan asking for the signed contract",
        "open Notes and write down three ideas for a birthday party", "search the web for the best headphones under ten thousand rupees", "scroll down a bit", "summarise this page for me", "translate this into Hindi",
        "click on the second result", "open WhatsApp and tell mum I'll be home by eight", "how many people live in Canada", "fill in this form with my details", "ask Claude to write a poem about the sea",
        "make the title bigger", "find my tax return from last year", "turn off Bluetooth", "reply that I can come on Thursday", "delete the last paragraph",
        "go back to the previous page", "open the budget sheet and tell me the total", "write a short thank you note to my landlord", "close all the tabs except this one", "add eggs to my shopping list",
        "I need you to open the Spring 2027 forecast folder", "can you play the liked songs playlist", "set a timer for ten minutes", "read this out to me", "open ChatGPT and ask it what to cook tonight"]
    private static let partial = [
        "send a message to Anaya", "I want you to open", "write an email to Rohan", "open WhatsApp and tell mum", "search the web for",
        "okay so what I need is", "open Notes and write down", "ask Claude to", "can you go to the website and", "message the family group saying that",
        "find the file that I", "reply to him saying", "in the budget sheet", "I'd like you to write a letter to my landlord because", "so when I open the",
        "add a new event on", "please email the team about", "open the folder named", "go to YouTube and search for", "tell Rohan that the meeting on Friday is",
        "could you first", "write a paragraph on the history of", "I was wondering if you could", "after that open the", "send an email to Rohan asking him",
        "the thing is that my", "open Spotify and then", "let my manager know that", "change the title of this document to", "if you look at the left side"]
    /// Written after the instructions were settled, and never used to adjust them.
    private static let freshWhole = ["open Safari and show me the news", "ping Farah that the keys are under the mat", "what did Neha say about the fee", "make a list of things to pack for Ladakh", "skip this song", "email the plumber asking when he can come", "switch to the other window and close it",
        "tell me what this chart shows", "put the kettle order in my notes", "search my files for the passport scan", "reply with a thumbs up", "rename this folder to Archive", "open settings and turn on Bluetooth", "read the last message from Arjun", "let Farah know I got the keys"]
    private static let freshPartial = ["ping Farah that", "open Safari and show me", "what did Neha say about", "email the plumber asking", "put this in my", "open Mail and tell Arjun", "once the page has loaded", "I need to send a letter to", "rename this folder to", "on the right hand side", "let Farah know",
        "right so basically", "write a reply to Arjun saying that I", "look in my files for the", "and after you've done that"]
    private static let long: [(String, Int, [String])] = [
        ("open the calendar and then open Spotify", 2, ["calendar", "spotify"]),
        ("message Anaya that I'm bringing the cake and the candles", 1, ["cake.*candles"]),
        ("email Rohan that the contract is signed and we can start on Monday, and then open my calendar", 2, ["signed.*monday", "calendar"]),
        ("open Notes and write a short poem about trains and rivers", 2, ["notes", "trains.*rivers"]),
        ("ask ChatGPT to compare Pune and Goa and suggest three places to eat", 1, ["compare.*three places"]),
        ("turn on dark mode, turn off the wifi and then open Mail", 3, ["dark", "wifi", "mail"]),
        ("um open the calendar, sorry, I mean open Notes, and write call the plumber", 2, ["notes", "plumber"]),
        ("play my liked songs and tell mum on WhatsApp that I'll be late", 2, ["liked songs", "mum.*late"]),
        ("which one is cheaper and does it have good reviews", 1, ["cheaper.*reviews"]),
        ("write an email to Rohan saying thanks for the lunch and the lovely gift", 1, ["lunch.*gift"])]

    static func run() async throws {
        let engine = Engine.shared, tappy = Operator.shared
        try await engine.wake(); _ = await engine.isFinished("open mail", after: "")
        var times: [Double] = [], early = 0, slow = 0
        for (list, want) in [(whole, true), (partial, false)] { for words in list {
            let began = Date(), said = await tappy.isWhole(words) ?? true; times.append(Date().timeIntervalSince(began))
            if said != want { if want { slow += 1 } else { early += 1 }; print("     \(want ? "would wait" : "CUTS OFF  "): \(words)") }
        } }
        var missed = 0
        for (list, want) in [(freshWhole, true), (freshPartial, false)] { for words in list { let said = await tappy.isWhole(words) ?? true; if said != want { missed += 1; print("     new, \(want ? "would wait" : "CUTS OFF  "): \(words)") } } }
        Checks.expect(missed <= 4, "phrases never seen before: \(30 - missed) of 30")
        times.sort()
        Checks.expect(early <= 2, "unfinished requests are waited for: \(partial.count - early) of \(partial.count)")
        Checks.expect(slow <= 2, "finished ones start without extra waiting: \(whole.count - slow) of \(whole.count)")
        print(String(format: "     judged in %.2f s (middle), %.2f s at most", times[times.count / 2], times.last!))
        var right = 0; times = []
        for (words, count, parts) in long {
            let began = Date(), jobs = await engine.jobs(in: words, after: ""); times.append(Date().timeIntervalSince(began))
            let all = jobs.joined(separator: " | ").lowercased(), good = jobs.count == count && parts.allSatisfy { part in jobs.contains { $0.lowercased().range(of: part, options: .regularExpression) != nil } }
            right += good ? 1 : 0; if !good { print("     “\(words)” → \(all)") }
        }
        times.sort()
        Checks.expect(right >= long.count - 1, String(format: "long requests are split rightly: \(right) of \(long.count), %.2f s (middle)", times[times.count / 2]))
        Checks.end("Listening")
    }
}
