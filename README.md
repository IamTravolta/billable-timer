# Billable Timer v0.4 (prototype)

A Mac app that starts timing as soon as you touch the keyboard, mouse or trackpad, in any app. It stops by itself when you go idle or lock your Mac, and it logs your time per client.

## Install (one time)
1. Unzip the download.
2. Open **Terminal**, type `bash ` (with a space after it), drag **Install Billable Timer.command** into the Terminal window, and press Enter.
   - Or: right-click the file in Finder → **Open** → **Open**.
3. If macOS asks to install the **Command Line Tools**, click Install. When it finishes, run step 2 again.

After that, **Billable Timer** is in your Applications folder with its own icon. It starts automatically when you log in, and a timer appears in your menu bar.

## The Dashboard
Open it from the menu bar timer → **Open Dashboard** (⌘D). It shows:
- **Live status:** Tracking (green), Idle (orange) or Paused (grey), plus which app and client the time is going to.
- **Idle countdown:** how long since your last input, and when the timer will stop counting.
- **Today's total:** the running clock and billable hours (rounded up to 6-minute units).
- **Per client:** a bar and billable hours for each client.
- **Day timeline:** coloured blocks across the day that show when you worked.
- **Log list:** every block (time, duration, client, app). Right-click a block to **move it to another client** or **delete** it. Use ‹ › to look at earlier days.

## Modes
- **Work** counts automatically while you use the keyboard and mouse, and stops after 5 min idle.
- **Meeting** and **Brainstorm** are started by you (Dashboard, or the menu bar ⌘M / ⌘B). They keep counting without typing, even if your Mac locks. You can give them an end time, and they check after 2 hours whether you're still going.
- **Call detection:** when your microphone has been in use for about 45 seconds (Teams, Zoom, Meet), a small box asks whether to log a meeting. If you say yes, the meeting stops by itself when the call ends. It only checks *whether* the mic is on and never listens. You can turn this off under Settings in the menu bar.
- **Add time:** forgot to start a meeting? Use **Add time** in the Dashboard and enter the type, client, start and end time.

## How tracking works
- After **5 min** with no input it stops, and the idle time is *not* counted. You can change this in the menu.
- When you come back after a break, it asks whether the time was a meeting, brainstorming, other work, or not billable.
- Sleep, screen lock and screen off always stop the clock.
- **Always bill <App> to <Client>**: a rule, e.g. every minute in Figma goes to Acme.

## Updates
The app checks this repository's Releases for a new version at launch and every 6 hours. When there is one, you'll see **⬆︎** next to the menu bar timer and a banner in the Dashboard. Click **Install update** and the app downloads the new version, replaces itself and reopens. You can also check by hand under **Settings → Check for updates now**.

## Your data
Saved only on your Mac: `~/Library/Application Support/BillableTimer/timelog.csv`. You can open it from the Dashboard (**Open CSV**) in Excel or Numbers.
It never records what you type. It only reads "seconds since last input" and "which app is in front".

## Uninstall
Quit from the menu bar, then drag **Billable Timer** from Applications to the Bin.
