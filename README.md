# iPhone iMessage Relay

Read and send your iMessages from any computer, through a spare iPhone.

```sh
curl "$RELAY/messages" -d '{"to": "+14155550123", "text": "Running late, sorry!"}' \
  -H "Authorization: Bearer $RELAY_KEY"
```

The phone does everything itself. You don't need a server or a Mac that stays on, there's no jailbreak, and your messages don't pass through anyone else's service.

It's built on [iphone-shortcut-relay](https://github.com/KrishKrosh/iphone-shortcut-relay), which can run any shortcut this way.

<p align="center">
  <img src="docs/app-resting.png" width="24%" alt="The black screen the app shows most of the time, with one small line saying Relay is on">
  <img src="docs/app-on.png" width="24%" alt="The app showing On, with a closed switch between Computer and Messages">
  <img src="docs/app-trouble.png" width="24%" alt="The app showing No Tailscale, with the wire cut on the computer side">
  <img src="docs/app-setup.png" width="24%" alt="The first setup step, Connect Tailscale">
</p>

## How it works

```mermaid
flowchart LR
  A[Your computer] -- HTTP over Tailscale --> B[iMessage Relay app]
  subgraph iPhone
    B -- notification --> C[Shortcut]
    C --> D[Messages]
    C -- answer --> B
  end
```

1. Your computer sends a request to the [app](ios/), which stays open on the iPhone.
2. The app posts a notification to its own phone. iOS 27 can start a [shortcut](shortcut/build.py) when a notification arrives, so the shortcut runs in the background while the app stays on screen.
3. The shortcut reads or sends with Apple's own Messages actions, and hands the answer back to the app.

In our tests, reading took about 2 seconds and sending about 1.

## What you need

- **A spare iPhone** on iOS 27, signed in to Messages with your Apple account, that can stay plugged in
- **A Mac with Xcode**, only to put the app on the phone
- **A free [Tailscale](https://tailscale.com) account**, so your computer can reach the phone from anywhere

## Setup

### 1. Set up Tailscale

Tailscale gives each of your devices a private address that only your other devices can reach.

1. On your computer, [install Tailscale](https://tailscale.com/download) and sign in.
2. On the iPhone, install [Tailscale from the App Store](https://apps.apple.com/app/tailscale/id1470499037) and sign in to **the same account**. Tap **Allow** when iOS asks to add a VPN.
3. Check that both show as connected in the Tailscale app.
4. Recommended: on the [Machines page](https://login.tailscale.com/admin/machines), open the iPhone's **⋯** menu and choose **Disable key expiry**. Otherwise the phone has to sign in again every few months.

### 2. Put the app on the phone

1. Get the code: `git clone https://github.com/KrishKrosh/iphone-imessage-relay.git`
2. Open `ios/Relay.xcodeproj` in Xcode.
3. Under **Signing & Capabilities** for the Relay target, pick your team and change the bundle identifier to something of your own, such as `com.yourname.relay`.
4. Plug in the phone, choose it at the top of the window, and press **Run**.

With a free Apple account the app stops opening after 7 days, and you have to run it from Xcode again. A paid developer account makes that a year.

### 3. Follow the steps in the app

1. **Connect Tailscale.** You've done this, so it shows the phone's address. Tap **Continue**.
2. **Add the shortcut.** Tap **Get the shortcut** and allow notifications. Tap **Download** in Safari, open the file, and tap **Add Shortcut**. Then, on the card that starts **When I receive a notification from**:
   - tap the app name and pick **iMessage Relay**, because your copy has its own bundle identifier
   - tap the arrow and turn on **Enabled**
3. **Connect your computer.** The app shows two `export` lines: the phone's address, and a key that lets you in. Send them to your computer, then tap **Turn on Relay**.

### 4. Try it

On your computer, paste the two `export` lines into a terminal, then read your latest messages:

```sh
curl "$RELAY/messages?limit=5" -H "Authorization: Bearer $RELAY_KEY"
```

Text yourself, using your own number:

```sh
curl "$RELAY/messages" -H "Authorization: Bearer $RELAY_KEY" \
  -d '{"to": "+14155550123", "text": "Hello from my computer"}'
```

If iOS asks what the shortcut may do, choose **Always Allow**. If a request gives up while you answer, run it again.

`export` lasts until you close the terminal window. To keep both lines for good, add them to `~/.zshrc` on a Mac, or `~/.bashrc` on most Linux computers.

That's it. Leave the phone plugged in with the app open.

## API

Every request needs the header `Authorization: Bearer <key>`. Errors come back as `{"error": "…"}` with a matching status code. Requests are handled one at a time, in order.

### `GET /messages`

Reads messages, newest first.

| Option | Default | |
|---|---|---|
| `since` | 24 hours before `before` | A date or time, such as `2026-12-30` or `2026-12-30T09:00:00Z` |
| `before` | now | The same |
| `limit` | 100 | From 1 to 100 |

```json
{
  "messages": [
    {
      "conversation": "Sam Rivera",
      "date": "2026-12-30T17:41:08Z",
      "id": "5d2f0c1a9be47c3386f01b2e",
      "sender": "Sam Rivera",
      "text": "Are we still on for Saturday?",
      "type": "Message"
    }
  ],
  "more": true
}
```

`more` is `true` when there may be older messages in the range. To get them, ask again with `before` set to the oldest `date` you received. `type` is `Reaction` for a tapback. A date without a time zone uses the phone's.

### `POST /messages`

Sends one text. `to` is a phone number with its country code, or an email address.

| Status | Meaning |
|---|---|
| `200` | Handed to Messages. iOS doesn't report delivery |
| `400` | Something is wrong with the number or text. Nothing was sent |
| `503`, `504` | The error says which: nothing was sent, or it **may have been sent**. Check before trying again |

A text is given to the shortcut once and never retried, so it can't go out twice.

### `GET /status`

Shows whether the relay is on, when it last answered a request, and its last problem.

## The phone's screen

After 15 seconds the app goes black except for one small line, which moves so it doesn't burn in. Tap to wake it.

| Screen | Meaning |
|---|---|
| Black, small blue dot | Working normally |
| Blue, **On** | The same, after you tap |
| Yellow, **No Tailscale** | Open the Tailscale app and connect |
| Yellow, **Stuck** | The last request failed. The reason is shown underneath |
| White or black, **Off** | Turned off. Nothing is read or sent |

## If something goes wrong

- **`curl` can't connect:** the app has to be open on screen, because iOS pauses other apps. Also check that Tailscale is connected on both devices.
- **"The shortcut did not start":** in the Shortcuts app, open **Automation** and check that the one for iMessage Relay is there and turned on. Edit it to check that it says **notification from iMessage Relay**.
- **"The shortcut started but did not finish":** look at the phone. iOS may be asking a question, so choose **Always Allow**.
- **After the phone restarts:** unlock it, check Tailscale, and open the app.
- **Reading stops with a message about large amounts of data:** turn on **Settings › Apps › Shortcuts › Advanced › Allow Sharing Large Amounts of Data**.

## Limits

- No group chats when sending, and no photos or files either way.
- iOS doesn't say which messages are yours. `sender` is the name Messages shows.
- iOS doesn't give messages an ID, so the app makes one from the contents. Renaming a contact changes it.
- Two conversations with exactly the same name look like one.

## Security

- **Anyone with the key can read your messages and text as you.** You can replace it in the app's settings.
- **Only your Tailscale devices can connect.** The app refuses everyone else, including others on the same Wi-Fi. The connection is plain `http` because Tailscale already encrypts it.
- **Nothing is stored.** The app passes each answer along and forgets it.
- **The phone stays unlocked** with your Apple account on it, so keep it somewhere safe.
- **There is no limit on sending.** Apple may restrict accounts that look like spam.

## Extra: keep a local copy

[`extras/sync.py`](extras/sync.py) is a small separate script that uses the API to copy your messages into a SQLite file. It needs only Python 3. With the two `export` lines set:

```sh
python3 extras/sync.py --file messages.sqlite --days 30 --every 120
```

The first run copies the last 30 days, and after that it checks every 120 seconds. The file isn't encrypted.

```sh
sqlite3 messages.sqlite "SELECT date, sender, text FROM messages ORDER BY date DESC LIMIT 10"
```

## Status

Early, and not affiliated with Apple. Tested on an iPhone 12 Pro with iOS 27.3.1: reading, sending, and recovering after another app was opened. Not tested yet: running for days unattended, and other iPhones.

## Development

```sh
cd ios && xcodebuild -scheme Relay -destination 'platform=iOS Simulator,name=iPhone 17' test
cd extras && python3 -m unittest
python3 shortcut/build.py    # rebuilds and signs the shortcut; needs a Mac
```

Several limits of the Messages actions were learned from [Unbubble](https://github.com/justlayme/unbubble) (GPL-3.0). No code was copied.

## License

[MIT](LICENSE)
