# ClaudeDive

Tell Claude what to do on your Mac, by typing or talking, and watch it happen live. It runs on your own Claude plan
through Claude Code, with no API key.

> Unofficial personal project. Not made, endorsed or supported by Anthropic or OpenAI. It was inspired by the idea behind
> OpenAI's Skydive and shares none of its code or artwork.

> **It can control your whole Mac.** macOS will ask you to grant Screen Recording and full control. Read
> [Safety](#safety) first, and watch it while it works.

## Install

```bash
scripts/install.sh
```

This builds the app, puts it in Applications and opens it.

Needs macOS 26 or later on Apple silicon, the Xcode Command Line Tools, and
[Claude Code](https://claude.com/product/claude-code). Setup walks through sign-in and permissions.

## Use

| | |
|---|---|
| Open or hide the bar | ⌃⌥ Space (change it in Settings) |
| Switch typing and talking | ⌘D with the bar focused |
| Change your mind mid-task | Type or say the new instruction |
| Take over | Move the mouse or type. Claude waits, then looks again before going on |
| Stop | Stop button, or Esc twice |
| Move the bar | Drag it to the left, centre or right of the top edge |

"Where do I…" makes Claude point at the screen. "Do it" makes it act.

## How it works

- **Account.** The app runs your installed, unmodified `claude` program, which holds the sign-in. ClaudeDive never
  sees a token. API-key variables are stripped, and it refuses to run if Claude Code reports an API key.
- **Speed.** One `claude` process stays warm. The screen is a live feed, so a fresh frame is always ready. Claude
  returns several steps at once and each one runs as soon as it's written, before the reply is finished. After acting,
  the app waits only until the screen stops changing.
- **Waiting.** The app watches only the windows of the app Claude is using, and ignores any spot that was already moving
  before the click, so a video or game elsewhere doesn't hold it up (`Sources/ClaudeDiveCore/Motion.swift`).
- **Languages.** Swift, compiled to native code, with C++ for packing screenshots (`Sources/ClaudeDiveFast`). The app's
  own computing is about a millisecond per step. Nearly all the rest is Claude thinking and apps responding.
- **Aim.** Each frame comes with a list of on-screen controls from macOS accessibility, so Claude usually picks a
  control rather than guessing a position.
- **Models.** Auto uses Haiku 5.5 for one-step requests ("open Safari") and Sonnet 5.6 for everything else, or when
  Haiku gets stuck. You can pin either. Model names are in `Sources/ClaudeDiveCore/Policy.swift`.
- **Voice.** Apple's on-device dictation, primed with the names of your apps. It waits longer when a sentence sounds
  unfinished ("open Safari and…") and reacts to "stop" at once. Pick the language in Settings.
- **Instant commands.** Plain requests such as "open Chrome", "scroll down" or "new tab" run without asking Claude
  (`Sources/ClaudeDiveCore/Reflex.swift`). Anything longer or unclear goes to Claude.
- **Reading.** Claude can choose menu bar items directly, zoom in on small text, and read a whole page or document without
  scrolling. In apps that expose few controls, such as games, text is recognized from the picture on this Mac.
- **Self-checks.** The app waits for pages to finish loading and tells Claude when typed text didn't appear.

## Safety

The app checks every step itself, whatever Claude says (`Sources/ClaudeDiveCore/Policy.swift`):

- Asks first: send, post, buy, pay, delete, submit, sign out, anything in a terminal, Return in chat and mail apps,
  and changes to privacy, password or user settings.
- Never: typing in password fields, opening non-web addresses, or pressing its own buttons.

Frames stay in memory, exclude ClaudeDive's own windows, and stop 20 seconds after a task. They are sent to Claude while
it works. The checks go by a control's name, so an unnamed button can slip past. Watch it when it matters.

## When something goes wrong

Choose **Copy Last Run** from the menu bar icon and paste it somewhere. It lists each step and its timing, and may include
text Claude typed. It is kept in memory only.

## Limits

- Claude doesn't take live video, so it gets the newest frame at each step rather than a continuous stream.
- Anthropic doesn't let developers offer Claude sign-in inside their own products without approval. Using this yourself with
  your own Claude Code is one thing; check with Anthropic before giving it to other people.

## Checks

```bash
build/dive-check              # offline: parser, safety rules, routing
build/dive-check --live auto  # real Claude on a pretend desktop (uses a little of your plan)
build/dive-check --hard 1920 auto  # a harder task: tiny text and an error to work around
```

## License

[MIT](LICENSE)
