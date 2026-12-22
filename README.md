# Docent · 导读

Read your course slides on a Mac with an AI tutor that has read the whole deck. Record the lecture, and afterwards get what the lecturer said that isn't on the slides, plus anything about how the course runs.

**English** · [中文](README.zh-CN.md)

Docent is a native macOS app. Open a course folder, page through PDF, PowerPoint or Word slides, and ask the AI about them: it has read the whole deck and sees the page you're on.

## What it does

**While reading**

- Press ⌘E to explain the current page. Select text, or Shift-drag a box around a figure or formula, to have it explained, translated or illustrated with examples. Or just ask (⌘L).
- Formulas, code, tables and diagrams render properly in answers; diagrams open in a zoomable preview and can be saved as images. Common misalignments in diagrams the model draws (labels on lines, text outside its box or cut off) are fixed on your Mac automatically.
- Have each page explained as you turn to it, and set how long answers are and how many diagrams and worked examples they include. You can add your own instructions, or edit the system prompt itself and restore the default at any time.
- **Pages and outline**: switch the sidebar to **Pages** for page thumbnails (pages with markup are marked), or to **Outline** for the deck's own table of contents, with the current section highlighted.
- **Find** (⌘F): search the whole deck with every match highlighted, and step through them with ⌘G. Phrases split across lines are found too, and so are scanned pages once their text is recognized.
- **Markup**: highlight, underline and strike through text, add comments to them, and add notes, text boxes and pen drawings. Save it back into the original PDF (the original is backed up first) or as a copy.
- **File list**: pin the decks you use most to the top, and collapse or expand every folder in one click (⌥-click a folder to include its subfolders). New files in the course folder show up on their own, and folders stay open the way you left them.

**While revising**

- **Study roadmap** (⇧⌘M): the deck's structure as one map. Pages you've asked about are marked as covered, so what's left stands out.
- **Study notes**: tell it your background and what this course expects, and explanations follow suit.
- **Chats**: start a new chat (⌘N) when you change topics; earlier chats stay in the deck's chat history, where you can switch back, rename or delete them. Long chats are condensed into a study record so it doesn't forget what was covered, automatically or right away from the context ring at the top of the AI panel.
- **Statistics**: reading time, questions, token usage and cost by day, deck and course.

**In class** (macOS 26 and later)

- Press ⇧⌘R to record. Transcription runs offline on your Mac and audio is never uploaded; live captions are optional.
- Afterwards, click **Organize with AI**: it fixes misheard terms in the transcript, lists **what the lecturer said that isn't on the slides** and **course arrangements** (exams, assignments, deadlines…), and tags the recording with the course code.
- Organized points appear in the margin of the matching slide; click one to jump to that moment of the recording.
- Ask about a lecture in the Lectures window: answers cite times like [12:05] that play the recording from there. AI can also suggest a title for a recording.

## Getting started

1. Download `Docent-vX.Y-macOS-arm64.zip` from the [latest release](https://github.com/XYoungSky/Docent/releases/latest), unzip it and move `Docent.app` to Applications. The app isn't notarized by Apple; if the first launch is blocked, click "Open Anyway" in System Settings → Privacy & Security.
2. Press ⌘O to open a course folder. Docent only reads course folders and doesn't change the files in them; the one exception is when you save markup back into a PDF (the original is backed up first).
3. In Settings → Model, add a provider, enter your API key (not needed for Codex CLI), click **Test connection** and choose a model.
4. Open a deck and press ⌘E.

**Requirements**: an Apple Silicon Mac with macOS 14 or later; lecture recording needs macOS 26 or later. Opening PowerPoint / Word files needs Microsoft Office; PDFs don't. Settings, API keys, chats, statistics and recordings are kept when you upgrade.

## Models and providers

Any OpenAI-compatible API works, and so does the Codex CLI signed in on your Mac. **Add Provider** offers these templates; keep up to 5 and switch between them from the model menu at the top of the AI panel:

| Template | Base URL | Notes |
|---|---|---|
| DeepSeek | `https://api.deepseek.com` | thinking on/off and adjustable effort; shows your account balance |
| Kimi Code (membership) | `https://api.kimi.com/coding/v1` | international accounts use `api.kimi.ai`; adjustable thinking effort; shows what's left of your membership limits. The membership is meant for coding; if requests are refused (403), use a Kimi Platform key |
| Kimi Platform | `https://api.moonshot.cn/v1` | keeps the cache for an hour by default, so follow-up questions cost less; adjustable thinking effort for K3 models; shows your account balance |
| OpenRouter | `https://openrouter.ai/api/v1` | one key for many providers; searchable model menu with prices; prompt caching for Claude models too; optionally only use providers that don't collect your data |
| Codex CLI (local, uses your ChatGPT plan) | none | uses the [Codex CLI](https://github.com/openai/codex) signed in on your Mac: no API key, it draws on the Codex allowance of your ChatGPT plan. Run `codex login` in Terminal first; Homebrew and npm installs are found automatically, otherwise enter the program's path. New Codex models show up in the model menu on their own, marked "New". Docent turns off all of Codex's tools so it only answers questions |
| Other | your own | local servers such as Ollama or LM Studio don't need a key |

- **A model per task**: a strong model for explanations, a cheap one for chores like condensing the study record or finding related decks. Set them in Settings → Model → Models by task; anything you don't set follows the explanation model.
- **Thinking effort**: change it from the button beside the input box or in Settings; models by task can have their own.
- **Saves tokens**: requests are laid out for the provider's cache, so on follow-up questions the deck is mostly billed at the cache price. The ring at the top of the AI panel shows how much context was used and how much hit the cache.
- **Adapts by itself**: when a model doesn't take images, has a shorter context than expected or rejects a parameter, Docent remembers and adjusts; rate limits and temporary errors are retried.

## Markup

Click the highlighter button in the toolbar (⇧⌘A) to open the markup toolbar:

- **Highlight, underline, strikethrough**: pick the tool and drag over text; it's marked when you let go. You don't need the toolbar for these: select text and use the floating bar or the right-click menu, or press ⌃⌘H to highlight.
- **Comment**: click a mark and choose **Comment** in the bar that appears. Marks with a comment show a small bubble at the end; hover over it to read the comment.
- **Note, text box**: click the page to add one and start typing.
- **Pen**: drag on the page to draw.

Click a mark to change its color or delete it; notes, text boxes and drawings can be dragged around; clicking a highlight also lets the AI explain the highlighted passage. ⌘Z undoes, ⇧⌘Z redoes.

Markup is saved in Docent as you go, so nothing is lost when you quit, and it follows a deck that's renamed or moved. To put it into a file, use the save button on the toolbar or the File menu:

- **Save to Original File** (⌘S): writes the markup into the original PDF, so Preview and other apps show it too. Docent asks before the first save and backs up the original in its data folder; **Restore Original File** brings it back. A dot on the highlighter button means some changes aren't in the original file yet.
- **Save As** (⌥⇧⌘S): saves a copy with the markup and leaves the original alone; if the deck has lecture notes, you can include them. This is the only option for PowerPoint and Word decks.

## Lecture recording

Requires macOS 26 or later; the first recording asks for microphone access.

1. **Record**: click the microphone in the toolbar or press ⇧⌘R. A recording bar appears below the slides with the time and level; pause, stop or show live captions from it. Audio is saved in 5-minute segments, so an unexpected quit loses at most the segment being recorded. Recording stops after 3 hours by default, with a reminder 5 minutes before.
2. **Transcribe**: each segment is transcribed on your Mac as soon as it's recorded. Choose the accent (US, UK, Australian and other English, or Mandarin) and the recognizer:
   - **Whisper** (default): OpenAI's open-source model, running on your Mac. Much more accurate with accents, distance or noise, and mishears fewer dates and numbers. Download the model (about 650 MB) in Settings → Lectures first; the first use takes a few minutes to prepare, and Standard is used until the model is there. A 15-minute lecture takes about 1–2 minutes.
   - **Standard**: the system recognizer; fast.
   - **Dictation**: uses terms from the open deck; best in quiet rooms close to the speaker.

   Existing recordings can be transcribed again with another recognizer from ⋯ → Re-transcribe in the Lectures window.
3. **Play back**: in the Lectures window (⌥⌘R, or the button at the bottom left of the sidebar), recordings are grouped by course code and searchable. Click a course to fold it (⌥-click folds them all), or hide the list for more room. The transcript follows playback; click any sentence to play from there. To rename a recording, ⋯ → Rename… has **Suggest**, which proposes three titles from the transcript.
4. **Organize with AI**: one click runs three steps:
   1. decide which decks in the course folder the lecture covered (you confirm the list) and tag the recording with the course code (e.g. ADS205);
   2. correct misheard words using the slides, as a **Corrected** version with every change marked;
   3. list what isn't on the slides (matched to slide pages) and the course arrangements.
5. **See it on the slides**: points matched to a page appear in its margin; click one to jump to that moment of the recording. Export a copy of the PDF with these notes; the original file is never changed.
6. **Ask about it**: click the speech bubble at the top right of the Lectures window to open **Lecture Q&A** beside the recording, and ask anything about the selected lecture. Answers draw on its transcript (the corrected version if there is one), the organized points and the decks you confirmed. Times like [12:05] play the recording from there, and “04-processes, page 3” opens the deck at that page. The chat is kept with the recording.

You can also import audio or video recorded on a phone or another device (Record → Import Audio…, or the button at the top left of the Lectures window); it is transcribed and organized the same way, and the original file is not changed.

The transcript, corrected version, supplements and course arrangements can all be exported as text or Markdown. Recording options are in Settings → Lectures: language, recognizer, quality (about 46 or 90 MB for 3 hours), length limit, and the space recordings use.

## Shortcuts

All can be changed in Settings → Shortcuts.

| Action | Shortcut | Action | Shortcut |
|---|---|---|---|
| Explain current page | ⌘E | Open course folder | ⌘O |
| Ask a question | ⌘L | Previous / next page | ⌥⌘↑ / ⌥⌘↓ |
| Stop generating | ⌘. | Zoom in / out / fit | ⌘= / ⌘- / ⌘0 |
| Study roadmap | ⇧⌘M | Show / hide sidebar | ⌃⌘S |
| Statistics | ⇧⌘S | Show / hide AI panel | ⌥⌘0 |
| Start / stop recording | ⇧⌘R | Lectures window | ⌥⌘R |
| Markup toolbar | ⇧⌘A | Highlight selected text | ⌃⌘H |
| Save markup to original file | ⌘S | Save copy with markup | ⌥⇧⌘S |
| Find in deck | ⌘F | Next / previous match | ⌘G / ⇧⌘G |
| New chat | ⌘N | Refresh file list | ⌘R |

The find and save shortcuts can't be changed.

## Privacy and data

- Course folders are read-only; Docent only writes to a PDF when you save markup back into it, and backs up the original in `~/Library/Application Support/Docent/Originals` before the first save. Docent keeps its data in `~/Library/Application Support/Docent` (chats, statistics, roadmaps, recordings, markup) and `~/Library/Caches/Docent` (conversion and text cache); API keys are in the macOS Keychain.
- When you ask, your provider receives the deck's text, the current page number and screenshot, your selection and recent messages.
- With DeepSeek or Kimi, opening Settings → Model or the context ring at the top of the AI panel looks up your remaining balance once, and only from the base URL you entered.
- With Codex CLI, requests go to OpenAI through the Codex on your Mac, using the account you signed in to Codex with. Docent doesn't read Codex's sign-in details, and sessions aren't saved in Codex.
- Recordings and transcripts stay on your Mac. They are sent to a model only when you click **Organize with AI** or **Suggest** (a title), or ask a question in **Lecture Q&A**: then the transcript goes along, with the text of the decks you checked. Nothing is sent automatically after transcription.
- Statistics never leave your Mac; clear them in Settings → Data. Delete recordings in the Lectures window.

## FAQ

**I renamed a deck or moved the course folder. Are my chats gone?** No. From 2.1, chats, statistics, course notes, markup and lecture notes on the slides follow a deck when it or its folder is renamed or moved.

**Will macOS ask for Keychain access after every upgrade?** No. Releases are signed with a fixed certificate, so Keychain and microphone permissions survive upgrades. If you build from source, see signing below.

**Do scanned PDFs work?** Yes. Pages without a text layer are recognized automatically (OCR), with progress shown below the slides.

**The Record menu is grayed out.** Lecture recording uses the system's offline speech recognition, which needs macOS 26 or later.

**How much am I spending?** Statistics shows token usage per day and per task; with OpenRouter it also shows the actual cost. With DeepSeek or Kimi, Settings → Model shows what's left on your account in the API's own unit (money for DeepSeek and Kimi Platform; percentage left and reset time for Kimi Code). Codex CLI counts against your ChatGPT plan; **Test connection** shows how much of the 5-hour and weekly limits you've used.

**Codex CLI says my sign-in has expired.** Run `codex login` in Terminal. `codex login status` can report that you're signed in even when the sign-in has expired; trust Docent's message.

## Building from source

Requires the Xcode Command Line Tools (`xcode-select --install`).

```bash
./scripts/build-app.sh            # → build/Products.noindex/Docent.app
./scripts/build-app.sh --install  # install straight to /Applications
./scripts/test.sh                 # run the tests
```

Builds are ad-hoc signed by default, so every rebuild looks like a new app to macOS and asks again for Keychain and microphone access. Run `./scripts/signing.sh create` once to make a self-signed certificate that later builds use; `./scripts/signing.sh export` backs it up so you can import it on another Mac.

```
Sources/Docent/
  App/        entry point, menu commands
  Models/     app state, current deck, chat, roadmap, lecture recording data and organizing
  Services/   model API, prompts, Office conversion, text extraction and OCR, settings, statistics,
              recording, transcription, playback, notes on slides
  Views/      main window, sidebar, reader, AI panel, recording bar, statistics, roadmap and Lectures windows
    Settings/ the Settings window, one file per page
Resources/Web/  answer renderer, figure preview, roadmap, Lectures window (third-party libraries bundled in vendor/)
Tests/          Swift Testing tests
scripts/        build, test, signing, vendor download, icon
```
